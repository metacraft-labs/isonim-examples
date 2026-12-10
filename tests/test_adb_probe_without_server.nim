## test_adb_probe_without_server — the adb device probe returns, and
## reports what it finds, whether or not an adb server is already running.
##
## The first `adb devices` on a host with no adb server starts one, and the
## server stays behind as a daemon. A probe that reads the client's output
## through a pipe `std/osproc` created never sees end-of-file, because the
## daemon inherits a copy of the pipe's write end, so the Android tests and
## `just test` hung on every host without a running adb server. The probe
## (`editor/backends/adb_process.nim`) must return in both cases.
##
## The test never touches the host's own adb server: it starts a private one
## on a free port (`ANDROID_ADB_SERVER_PORT`) and stops it at the end. Each
## probe runs in a child process (this binary, `--adb-probe`), so a probe
## that hangs fails the test after a deadline instead of hanging it.
##
## It needs `adb` on `PATH` (the dev shell's `android-tools`), and no device:
## with a device or emulator attached the probe counts it, and the test still
## checks only that the probe returned.

import std/[net, os, osproc, strutils, times, unittest]

when defined(posix):
  import editor/backends/adb_process

  const
    ProbeFlag = "--adb-probe"
    ProbeDeadline = initDuration(seconds = 30)
    ProbeCountCap = 100
    PortVar = "ANDROID_ADB_SERVER_PORT"

  # Child mode: probe once and report the device count as the exit code.
  if paramCount() >= 1 and paramStr(1) == ProbeFlag:
    quit(min(adbDeviceCount(), ProbeCountCap))

  proc freeTcpPort(): int =
    let sock = newSocket()
    defer: sock.close()
    sock.setSockOpt(OptReuseAddr, true)
    sock.bindAddr(Port(0), "127.0.0.1")
    sock.getLocalAddr()[1].int

  proc runWithDeadline(exe: string; args: openArray[string];
                       deadline: Duration): tuple[finished: bool; code: int] =
    ## Runs `exe args` with the caller's own streams (no pipe of ours for
    ## anything to inherit) and waits at most `deadline` for it to exit.
    let p = startProcess(exe, args = @args,
                         options = {poParentStreams})
    defer: p.close()
    let stop = getTime() + deadline
    while p.running:
      if getTime() > stop:
        p.kill()
        discard p.waitForExit()
        return (false, -1)
      sleep(50)
    (true, p.waitForExit())

  proc stopPrivateServer() =
    let adb = findExe("adb")
    if adb.len > 0:
      discard runWithDeadline(adb, ["kill-server"], initDuration(seconds = 10))

  proc probe(): tuple[finished: bool; code: int] =
    runWithDeadline(getAppFilename(), [ProbeFlag], ProbeDeadline)

  suite "adb device probe without a running adb server":

    test "adb is on PATH":
      if findExe("adb").len == 0:
        echo "adb is not on PATH. This test needs the dev shell's " &
          "android-tools (no device or emulator)."
      check findExe("adb").len > 0

    test "the probe returns when it has to start the adb server, and again once it runs":
      require findExe("adb").len > 0
      let port = freeTcpPort()
      putEnv(PortVar, $port)
      defer:
        stopPrivateServer()
        delEnv(PortVar)
      # No server listens on a port nobody holds, so the first probe starts
      # one; the second finds it running.
      let first = probe()
      if not first.finished:
        echo "`adb devices` did not return within ", ProbeDeadline,
          " while starting an adb server on port ", port, "."
      check first.finished
      check first.code in 0 .. ProbeCountCap
      let second = probe()
      check second.finished
      check second.code in 0 .. ProbeCountCap
      check second.code == first.code

    test "runAdb reports a missing adb as exit code 127":
      let savedPath = getEnv("PATH")
      putEnv("PATH", getTempDir() / "isonim-no-adb-here")
      defer: putEnv("PATH", savedPath)
      let (output, code) = runAdb(["devices"])
      check code == AdbNotFoundExitCode
      check output.len == 0
      check adbDeviceCount() == 0

    test "parseAdbDevices counts only devices in the device state":
      let listing = "List of devices attached\n" &
        "emulator-5554\tdevice\n" &
        "R58M123ABC\tunauthorized\n" &
        "0123456789\toffline\n" &
        "192.168.1.20:5555\tdevice product:x model:y\n\n"
      check parseAdbDevices(listing) == 2
      check parseAdbDevices("List of devices attached\n\n") == 0

    test "no test or launcher reads adb output through std/osproc":
      # Reading adb's output through a pipe std/osproc created is what hung;
      # every adb call goes through runAdb instead.
      let root = currentSourcePath().parentDir.parentDir
      var offenders: seq[string] = @[]
      for dir in ["tests", "editor"]:
        for path in walkDirRec(root / dir):
          if not path.endsWith(".nim") or path == currentSourcePath():
            continue
          var lineNo = 0
          for line in readFile(path).splitLines:
            inc lineNo
            let code = line.split("#")[0]
            for call in ["execCmdEx(\"adb", "execProcess(\"adb",
                         "startProcess(\"adb", "startProcess(AdbBin"]:
              if call in code:
                offenders.add path.relativePath(root) & ":" & $lineNo
      if offenders.len > 0:
        echo "adb run through std/osproc at: ", offenders.join(", ")
      check offenders.len == 0
else:
  suite "adb device probe without a running adb server":
    test "POSIX hosts only":
      check true
