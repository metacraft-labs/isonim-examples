## tests/helpers/adb_devices.nim — how many Android devices `adb devices`
## reports.
##
## The command runs through `editor/backends/adb_exec.runAdb`, never through
## `osproc`. When no adb server is running, the `adb` client starts one, and
## that daemon keeps every descriptor it inherited for as long as it runs: a
## pipe the test reads the client's output from (so the test never sees
## end-of-file), and, because `osproc` leaves its pipes inheritable, the
## stdout of every launcher the test spawned earlier (so the test waits on a
## launcher forever). `runAdb` gives the client nothing but `/dev/null` and a
## temporary file, so a server it starts holds nothing anyone waits on. The
## Android launcher runs its own `adb` commands the same way.
##
## The server is left running when the test exits, as it is after any `adb`
## command. Stopping it at exit was tried, and is wrong here: `just test`
## runs the Android tests in parallel, so the server one test started is the
## server another test, or the launcher it spawned, is talking to at that
## moment.

import std/strutils

import editor/backends/adb_exec

proc adbDeviceCount*(): int =
  ## The number of devices `adb devices` lists in the `device` state; 0 when
  ## adb is missing from PATH or fails, and on a host without POSIX process
  ## control (the Android tests run on Linux and macOS only).
  when defined(posix):
    try:
      let (output, code) = runAdb(["devices"])
      if code != 0:
        return 0
      for line in output.splitLines:
        let parts = line.splitWhitespace
        if parts.len >= 2 and parts[1] == "device":
          inc result
    except OSError:
      result = 0
  else:
    result = 0
