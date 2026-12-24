#!/usr/bin/env python3
"""The Python half of runtime/build.sh: reads the lock, unpacks archives safely, checks the links of the staged Mach-O files
and writes runtime.json.

	python3 -I runtime/build.py downloads LOCK
		one line per download: FILE, URL, SHA256, FORMULA (FORMULA is set for Homebrew bottles, which need a token)
	python3 -I runtime/build.py value LOCK KEY[.KEY...]
		one value of the lock, such as qemu.version
	python3 -I runtime/build.py bottles LOCK
		one line per bottle: FORMULA, VERSION, ROOT, FILE, LIBRARIES, LICENSE_FILES, PKG_CONFIG, SOURCE_FILE,
		SOURCE_LICENSE_FILES (lists separated by spaces; PKG_CONFIG is NAME=VERSION pairs)
	Fields are separated by the ASCII unit separator (0x1f), so that empty fields survive the shell's read.
	python3 -I runtime/build.py extract ARCHIVE DIRECTORY ROOT
		unpacks a tar archive into DIRECTORY after checking that every member is under ROOT and that no link leaves it
	python3 -I runtime/build.py check-links RUNTIME [--tool otool|llvm-objdump]
		checks that every Mach-O file under RUNTIME loads only system libraries and @rpath/NAME libraries staged in
		RUNTIME/lib, with a compatibility version the staged library satisfies
	python3 -I runtime/build.py runtime-json --lock LOCK --runtime DIRECTORY --version VERSION --patches DIRECTORY --commit COMMIT
		writes DIRECTORY/runtime.json: versions, patches, the source commit and the SHA-256 of every file

Standard library only, so it runs with the python3 of a Mac with the Xcode command line tools, and on Linux for the parts that
do not need a Mac. Run it with -I: the archives it reads are untrusted until build.sh has checked their SHA-256.
"""
import argparse
import hashlib
import json
import os
import posixpath
import re
import stat
import subprocess
import sys
import tarfile

NAME = "bxos-try-runtime-macos-arm64"
# system libraries QEMU may load from the system itself
SYSTEM_PREFIXES = ("/usr/lib/", "/System/Library/")
SEPARATOR = "\x1f"


def fail(message):
	print("build.py: " + message, file=sys.stderr)
	sys.exit(1)


def load(path):
	with open(path, encoding="utf-8") as source:
		return json.load(source)


def sha256(path):
	digest = hashlib.sha256()
	with open(path, "rb") as source:
		for block in iter(lambda: source.read(1 << 20), b""):
			digest.update(block)
	return digest.hexdigest()


def command_downloads(arguments):
	lock = load(arguments.lock)
	rows = [(lock["qemu"]["file"], lock["qemu"]["url"], lock["qemu"]["sha256"], "")]
	for bottle in lock["bottles"]:
		rows.append((bottle["file"], bottle["url"], bottle["sha256"], bottle["formula"]))
	for bottle in lock["bottles"]:
		source = bottle["source"]
		rows.append((source["file"], source["url"], source["sha256"], ""))
	for row in rows:
		if not re.fullmatch(r"[A-Za-z0-9._+-]+", row[0]) or not re.fullmatch(r"[0-9a-f]{64}", row[2]):
			fail("bad file name or SHA-256 in the lock: %r" % (row,))
		if not row[1].startswith("https://"):
			fail("not an https URL in the lock: " + row[1])
		print(SEPARATOR.join(row))


def command_value(arguments):
	value = load(arguments.lock)
	for key in arguments.key.split("."):
		value = value[key]
	print(value)


def command_bottles(arguments):
	for bottle in load(arguments.lock)["bottles"]:
		if not re.fullmatch(r"[a-z0-9][a-z0-9-]*", bottle["formula"]):
			fail("bad formula name: " + bottle["formula"])
		print(SEPARATOR.join([
			bottle["formula"], bottle["version"], bottle["root"], bottle["file"],
			" ".join(bottle["libraries"]), " ".join(bottle["licenseFiles"]),
			" ".join("%s=%s" % pair for pair in sorted(bottle["pkgConfig"].items())),
			bottle["source"]["file"], " ".join(bottle["source"].get("licenseFiles", [])),
		]))


def safe_name(name):
	while name.startswith("./"):
		name = name[2:]
	if not name or name.startswith("/"):
		fail("unsafe archive path: %r" % name)
	normal = posixpath.normpath(name)
	if normal in ("", ".", "..") or normal.startswith("../"):
		fail("unsafe archive path: %r" % name)
	return normal


def command_extract(arguments):
	root = safe_name(arguments.root)
	try:
		archive = tarfile.open(arguments.archive)
	except (OSError, tarfile.TarError) as error:
		fail("not a readable tar archive: %s: %s" % (arguments.archive, error))
	with archive:
		members = archive.getmembers()
		for member in members:
			name = safe_name(member.name)
			if name != root and not name.startswith(root + "/"):
				fail("%s: member outside %s: %r" % (arguments.archive, root, member.name))
			if member.isdev() or member.isfifo():
				fail("%s: device or fifo in the archive: %r" % (arguments.archive, member.name))
			if member.issym() or member.islnk():
				target = member.linkname
				if member.issym():
					target = posixpath.join(posixpath.dirname(name), target)
				target = safe_name(target)
				if target != root and not target.startswith(root + "/"):
					fail("%s: link leaves %s: %r -> %r" % (arguments.archive, root, member.name, member.linkname))
		os.makedirs(arguments.directory, exist_ok=True)
		if hasattr(tarfile, "data_filter"):
			archive.extractall(arguments.directory, members=members, filter="data")
		else:
			archive.extractall(arguments.directory, members=members)


def is_macho(path):
	with open(path, "rb") as source:
		magic = source.read(4)
	return magic in (b"\xcf\xfa\xed\xfe", b"\xfe\xed\xfa\xcf", b"\xca\xfe\xba\xbe", b"\xbe\xba\xfe\xca")


LINK = re.compile(r"^\s*(\S.*?) \(compatibility version ([0-9.]+), current version ([0-9.]+)\)\s*$")


def links(tool, path):
	"""The install name of a dylib (or None) and its dependencies as [(name, compatibility)]."""
	if tool == "otool":
		listed = subprocess.run(["otool", "-L", path], check=True, capture_output=True, text=True).stdout
		identity = subprocess.run(["otool", "-D", path], check=True, capture_output=True, text=True).stdout
	else:
		listed = subprocess.run(["llvm-objdump", "--macho", "--dylibs-used", path], check=True, capture_output=True, text=True).stdout
		identity = subprocess.run(["llvm-objdump", "--macho", "--dylib-id", path], check=True, capture_output=True, text=True).stdout
	identity_lines = [line.strip() for line in identity.splitlines()[1:] if line.strip()]
	own = identity_lines[0] if identity_lines else None
	entries = []
	for line in listed.splitlines()[1:]:
		match = LINK.match(line)
		if match:
			entries.append((match.group(1), match.group(2), match.group(3)))
	# otool -L lists a dylib's own install name first
	if own and entries and entries[0][0] == own:
		own_entry = entries.pop(0)
	else:
		own_entry = None
	return own_entry, [(name, compatibility) for name, compatibility, _ in entries]


def version_tuple(text):
	return tuple(int(part) for part in text.split("."))


def command_check_links(arguments):
	runtime = os.path.abspath(arguments.runtime)
	library_folder = os.path.join(runtime, "lib")
	images = []
	for folder, _, names in os.walk(runtime):
		for name in sorted(names):
			path = os.path.join(folder, name)
			if not os.path.islink(path) and is_macho(path):
				images.append(path)
	if not images:
		fail("no Mach-O files under " + runtime)
	staged = {}
	for path in images:
		own, _ = links(arguments.tool, path)
		if os.path.dirname(path) == library_folder:
			if not own:
				fail("%s has no install name" % path)
			if own[0] != "@rpath/" + os.path.basename(path):
				fail("%s has install name %s, not @rpath/%s" % (path, own[0], os.path.basename(path)))
			# dyld refuses a library whose compatibility version is older than the one its user was linked with
			staged[os.path.basename(path)] = own[1]
	problems = []
	for path in images:
		relative = os.path.relpath(path, runtime)
		_, dependencies = links(arguments.tool, path)
		for name, compatibility in dependencies:
			if name.startswith(SYSTEM_PREFIXES):
				continue
			if not name.startswith("@rpath/"):
				problems.append("%s loads %s, which is neither a system library nor @rpath" % (relative, name))
				continue
			base = name[len("@rpath/"):]
			if base not in staged:
				problems.append("%s loads %s, which is not in lib/" % (relative, name))
			elif version_tuple(staged[base]) < version_tuple(compatibility):
				problems.append("%s needs %s compatibility version %s, lib/%s is %s" % (relative, name, compatibility, base, staged[base]))
		print("ok  %s: %d libraries" % (relative, len(dependencies)))
	if problems:
		fail("\n".join(problems))


def read_build(path, version):
	"""The build stamp for runtime.json: scripts/release.sh metadata --json FILE in CI, empty for a local build."""
	if not path:
		return {}
	metadata = load(path)
	if metadata.get("version") != version:
		fail("%s is for version %s, not %s" % (path, metadata.get("version"), version))
	keys = ("build_version", "build_id", "build_date", "revision", "channel")
	return {key: metadata[key] for key in keys if key in metadata}


def command_runtime_json(arguments):
	lock = load(arguments.lock)
	runtime = os.path.abspath(arguments.runtime)
	target = os.path.join(runtime, "runtime.json")
	files = {}
	for folder, folders, names in os.walk(runtime):
		folders.sort()
		for name in sorted(names):
			path = os.path.join(folder, name)
			if path == target:
				continue
			if os.path.islink(path) or not stat.S_ISREG(os.lstat(path).st_mode):
				fail("not a regular file: " + path)
			files[os.path.relpath(path, runtime).replace(os.sep, "/")] = {"sha256": sha256(path), "size": os.path.getsize(path)}
	with open(os.path.join(arguments.patches, "series"), encoding="utf-8") as series:
		patch_names = [line.strip() for line in series if line.strip() and not line.startswith("#")]
	patches = [{"file": name, "sha256": sha256(os.path.join(arguments.patches, name))} for name in patch_names]
	manifest = {
		"schema": 1,
		"name": NAME,
		"version": arguments.version,
		"system": "macos",
		"arch": "aarch64",
		"minimumMacOS": lock["minimumMacOS"],
		"program": "bin/qemu-system-aarch64",
		"firmware": {"code": "share/qemu/edk2-aarch64-code.fd", "vars": "share/qemu/edk2-arm-vars.fd"},
		"entitlements": "qemu.entitlements",
		"build": read_build(arguments.build, arguments.version),
		"qemu": {
			"version": lock["qemu"]["version"],
			"url": lock["qemu"]["url"],
			"sha256": lock["qemu"]["sha256"],
			"license": lock["qemu"]["license"],
			"accelerators": ["hvf", "tcg"],
			"display": "cocoa",
			"patches": patches,
		},
		"dtc": {"url": lock["dtc"]["url"], "commit": lock["dtc"]["commit"]},
		"libraries": [
			{"formula": bottle["formula"], "version": bottle["version"], "bottle": bottle["url"], "sha256": bottle["sha256"],
			 "license": bottle["license"], "source": bottle["source"]["url"], "sourceSha256": bottle["source"]["sha256"]}
			for bottle in lock["bottles"]
		],
		"repository": "https://github.com/ortus-boxlang/bx-os-try-mac",
		"commit": arguments.commit,
		"files": files,
	}
	with open(target, "w", encoding="utf-8") as output:
		json.dump(manifest, output, indent="\t")
		output.write("\n")
	print("wrote %s (%d files)" % (target, len(files)))


def main():
	parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
	commands = parser.add_subparsers(dest="command", required=True)
	command = commands.add_parser("downloads")
	command.add_argument("lock")
	command.set_defaults(run=command_downloads)
	command = commands.add_parser("value")
	command.add_argument("lock")
	command.add_argument("key")
	command.set_defaults(run=command_value)
	command = commands.add_parser("bottles")
	command.add_argument("lock")
	command.set_defaults(run=command_bottles)
	command = commands.add_parser("extract")
	command.add_argument("archive")
	command.add_argument("directory")
	command.add_argument("root")
	command.set_defaults(run=command_extract)
	command = commands.add_parser("check-links")
	command.add_argument("runtime")
	command.add_argument("--tool", choices=["otool", "llvm-objdump"], default="otool")
	command.set_defaults(run=command_check_links)
	command = commands.add_parser("runtime-json")
	command.add_argument("--lock", required=True)
	command.add_argument("--runtime", required=True)
	command.add_argument("--version", required=True)
	command.add_argument("--patches", required=True)
	command.add_argument("--commit", required=True)
	command.add_argument("--build", help="scripts/release.sh metadata --json FILE: stamps runtime.json with the build")
	command.set_defaults(run=command_runtime_json)
	arguments = parser.parse_args()
	arguments.run(arguments)


if __name__ == "__main__":
	main()
