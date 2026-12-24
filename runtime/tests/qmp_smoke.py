#!/usr/bin/env python3
"""Smoke test for the Try BxOS QEMU runtime: starts QEMU with the arguments the app's LaunchPlan uses on macOS, on a blank
disk, and checks that

- QMP answers and the machine is running,
- the status port (a virtio-serial chardev on a Unix socket) accepts a connection,
- the shared folder's virtio-9p device is there, with the app's mount tag,
- UEFI writes its boot manager text on the serial log,
- a screendump of the UEFI screen is not one flat color,
- QEMU quits through QMP with exit status 0.

	python3 -I runtime/tests/qmp_smoke.py --qemu dist/qemu/bin/qemu-system-aarch64 \\
		--code dist/qemu/share/qemu/edk2-aarch64-code.fd --vars dist/qemu/share/qemu/edk2-arm-vars.fd \\
		[--accelerator tcg|hvf] [--display none|cocoa] [--output DIRECTORY] [--plain-share]

Differences from the app, on purpose: the disk is blank (so UEFI stops in its boot manager), and the accelerator and display
are arguments. CI uses --accelerator tcg (GitHub's Mac runners cannot run HVF) and --display none (no window needed); the app
uses -accel hvf -cpu host and -display cocoa. --plain-share leaves out the guest_owner_uid and guest_owner_gid options, which
only exist with patches/qemu-9p-guest-owner.patch, so a distribution's QEMU can run the test on Linux.

Standard library only, so it runs with the python3 of a Mac runner or a Linux machine.
"""
import argparse
import json
import os
import shutil
import socket
import subprocess
import sys
import tempfile
import time

UEFI_MARKERS = (b"UEFI Interactive Shell", b"Shell>", b"BdsDxe", b"Press ESC in", b"Start PXE over", b"Boot0")


class Failure(Exception):
	pass


class Qmp:
	def __init__(self, path, timeout, process):
		deadline = time.time() + timeout
		while True:
			self.connection = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
			try:
				self.connection.connect(path)
				break
			except OSError:
				self.connection.close()
				if process.poll() is not None:
					raise Failure("QEMU exited with %s before QMP opened" % process.returncode)
				if time.time() > deadline:
					raise Failure("the QMP socket did not open: " + path)
				time.sleep(0.2)
		self.connection.settimeout(30)
		self.buffer = b""
		greeting = self.read()
		if "QMP" not in greeting:
			raise Failure("no QMP greeting: %r" % greeting)
		self.version = greeting["QMP"]["version"]["qemu"]
		self.command("qmp_capabilities")

	def read(self):
		while b"\n" not in self.buffer:
			chunk = self.connection.recv(65536)
			if not chunk:
				raise Failure("QMP closed the connection")
			self.buffer += chunk
		line, self.buffer = self.buffer.split(b"\n", 1)
		return json.loads(line)

	def command(self, name, **arguments):
		message = {"execute": name}
		if arguments:
			message["arguments"] = arguments
		self.connection.sendall(json.dumps(message).encode() + b"\n")
		while True:
			reply = self.read()
			if "event" in reply:
				continue
			if "error" in reply:
				raise Failure("QMP %s: %s" % (name, reply["error"]))
			return reply["return"]


def option_value(value):
	"""A value inside a QEMU option list: QEMU reads a doubled comma as a comma (as bxtryapp.util.Qemu.optionValue)."""
	return value.replace(",", ",,")


def screen_is_flat(path):
	"""Whether a binary PPM (P6) image is one color, or not a PPM at all."""
	with open(path, "rb") as image:
		data = image.read()
	fields = []
	position = 0
	while len(fields) < 4:
		while position < len(data) and data[position:position + 1].isspace():
			position += 1
		if data[position:position + 1] == b"#":
			position = data.index(b"\n", position)
			continue
		start = position
		while position < len(data) and not data[position:position + 1].isspace():
			position += 1
		fields.append(data[start:position])
	if fields[0] != b"P6":
		return True
	pixels = data[position + 1:]
	first = pixels[:3]
	return len(pixels) < 6 or pixels == first * (len(pixels) // 3)


def launch_arguments(options, work, share):
	"""The app's macOS arguments (bxtryapp.models.LaunchPlan with bxtryapp.util.Qemu), with the accelerator and display passed in."""
	if options.accelerator == "hvf":
		accelerator = ["-accel", "hvf", "-cpu", "host"]
	else:
		accelerator = ["-accel", "tcg,thread=multi", "-cpu", "max"]
	share_device = "local,id=hs0,path=" + option_value(share) + ",security_model=none,multidevs=remap"
	if not options.plain_share:
		share_device += ",guest_owner_uid=1000,guest_owner_gid=1000"
	return [options.qemu, "-name", "Try BxOS", "-machine", "virt,gic-version=3"] + accelerator + [
		"-smp", str(options.cpus), "-m", str(options.memory),
		"-drive", "if=pflash,format=raw,readonly=on,file=" + option_value(options.code),
		"-drive", "if=pflash,format=raw,file=" + option_value(os.path.join(work, "vars.fd")),
		"-drive", "file=" + option_value(os.path.join(work, "disk.img")) + ",format=raw,if=virtio,discard=unmap",
		"-device", "virtio-gpu-pci", "-display", options.display,
		"-device", "qemu-xhci", "-device", "usb-tablet", "-device", "usb-kbd",
		"-netdev", "user,id=n0", "-device", "virtio-net-pci,netdev=n0,romfile=",
		"-device", "virtio-serial-pci",
		"-chardev", "socket,id=trystatus,path=" + option_value(os.path.join(work, "status.sock")) + ",server=on,wait=off",
		"-device", "virtserialport,chardev=trystatus,name=io.bxos.try.status",
		"-qmp", "unix:" + option_value(os.path.join(work, "qmp.sock")) + ",server=on,wait=off",
		"-smbios", "type=11,value=io.systemd.credential:bxostry.host=macos",
		"-fsdev", share_device,
		"-device", "virtio-9p-pci,fsdev=hs0,mount_tag=bxostry.share,romfile=",
		"-serial", "file:" + os.path.join(work, "serial.log"),
	]


def check(options, process, work, output):
	qmp = Qmp(os.path.join(work, "qmp.sock"), 30, process)
	print("ok   QMP greeting, QEMU %(major)d.%(minor)d.%(micro)d" % qmp.version)
	status = qmp.command("query-status")
	if status["status"] != "running":
		raise Failure("the machine is %s, not running" % status["status"])
	print("ok   query-status: running")

	chardevs = [chardev["label"] for chardev in qmp.command("query-chardev")]
	if "trystatus" not in chardevs:
		raise Failure("no trystatus chardev in %s" % chardevs)
	status_port = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
	status_port.settimeout(10)
	status_port.connect(os.path.join(work, "status.sock"))
	status_port.close()
	print("ok   the status port socket accepts a connection")

	tree = qmp.command("human-monitor-command", **{"command-line": "info qtree"})
	if "virtio-9p-pci" not in tree or 'mount_tag = "bxostry.share"' not in tree or 'fsdev = "hs0"' not in tree:
		raise Failure("no virtio-9p-pci device with mount_tag bxostry.share and fsdev hs0 in info qtree")
	print("ok   virtio-9p-pci with mount_tag bxostry.share")

	serial = os.path.join(work, "serial.log")
	deadline = time.time() + options.timeout
	seen = None
	while seen is None:
		if process.poll() is not None:
			raise Failure("QEMU exited with %s" % process.returncode)
		if time.time() > deadline:
			raise Failure("no UEFI text on the serial log within %d seconds" % options.timeout)
		if os.path.exists(serial):
			with open(serial, "rb") as log:
				text = log.read()
			seen = next((marker for marker in UEFI_MARKERS if marker in text), None)
		time.sleep(1)
	print("ok   UEFI on the serial log: %s" % seen.decode())

	# the boot manager draws its screen around the time it writes to the serial port; give it a moment
	screen = os.path.join(output, "uefi.ppm")
	for _ in range(10):
		time.sleep(2)
		qmp.command("screendump", filename=screen)
		time.sleep(0.5)
		if os.path.exists(screen) and not screen_is_flat(screen):
			break
	else:
		raise Failure("the screendump is one flat color: " + screen)
	print("ok   the screendump is not flat: " + screen)

	qmp.command("quit")
	try:
		process.wait(timeout=30)
	except subprocess.TimeoutExpired:
		raise Failure("QEMU did not exit within 30 seconds of quit")
	if process.returncode != 0:
		raise Failure("QEMU exited with %s after quit" % process.returncode)
	print("ok   QEMU quit through QMP, exit status 0")


def main():
	parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
	parser.add_argument("--qemu", required=True, help="the qemu-system-aarch64 program")
	parser.add_argument("--code", required=True, help="the UEFI code (edk2-aarch64-code.fd)")
	parser.add_argument("--vars", required=True, help="the UEFI variables template (edk2-arm-vars.fd or edk2-aarch64-vars.fd)")
	parser.add_argument("--accelerator", choices=["tcg", "hvf"], default="tcg")
	parser.add_argument("--display", default="none", help="none (default) or cocoa")
	parser.add_argument("--output", default="smoke-output", help="where the logs and the screendump go")
	parser.add_argument("--timeout", type=int, default=300, help="seconds to wait for UEFI on the serial log")
	parser.add_argument("--cpus", type=int, default=2)
	parser.add_argument("--memory", type=int, default=2048, help="MiB")
	parser.add_argument("--plain-share", action="store_true", help="leave out guest_owner_uid and guest_owner_gid")
	options = parser.parse_args()
	options.qemu = os.path.abspath(options.qemu)
	options.code = os.path.abspath(options.code)

	output = os.path.abspath(options.output)
	os.makedirs(output, exist_ok=True)
	# a Unix socket path has room for about 104 bytes on macOS, so the sockets go in a short folder under /tmp
	work = tempfile.mkdtemp(prefix="bxostry-smoke-", dir="/tmp")
	share = os.path.join(work, "share")
	os.makedirs(share)
	with open(os.path.join(work, "disk.img"), "wb") as disk:
		disk.truncate(1 << 30)
	# the app copies the template the same way (LaunchPlan prepare)
	shutil.copyfile(options.vars, os.path.join(work, "vars.fd"))

	arguments = launch_arguments(options, work, share)
	print("+ " + " ".join(arguments), flush=True)
	log_path = os.path.join(output, "qemu.log")
	failure = None
	with open(log_path, "wb") as log:
		process = subprocess.Popen(arguments, stdout=log, stderr=subprocess.STDOUT, stdin=subprocess.DEVNULL)
		try:
			check(options, process, work, output)
		except (Failure, OSError, ValueError) as error:
			failure = str(error)
		finally:
			if process.poll() is None:
				process.kill()
				process.wait()
			if os.path.exists(os.path.join(work, "serial.log")):
				shutil.copyfile(os.path.join(work, "serial.log"), os.path.join(output, "serial.log"))
			shutil.rmtree(work, ignore_errors=True)
	if failure:
		print("FAIL " + failure)
		with open(log_path, "rb") as log:
			sys.stdout.write(log.read().decode(errors="replace")[-4000:])
		sys.exit(1)
	print("PASS")


if __name__ == "__main__":
	main()
