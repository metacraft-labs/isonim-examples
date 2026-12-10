## editor/backends/adb_process.nim — runs `adb` without handing it a
## descriptor the caller waits on.
##
## The first `adb` command on a host with no adb server running starts one
## (`adb fork-server server`), and that server stays behind as a daemon. Any
## descriptor the daemon inherits stays open for as long as it runs, so a
## caller that reads the client's output until end-of-file never returns when
## the daemon holds the write end of that output. Nim's `std/osproc`
## (`execCmdEx`, `execProcess`, `startProcess` with pipes) leaves the
## original pipe descriptors open in the child next to the copies it puts on
## 0-2, so `execCmdEx("adb devices")` hangs on any host where no adb server
## was already running.
##
## `runAdb` therefore starts the client itself: its stdin is `/dev/null`, its
## stdout and stderr go to a temporary file, and every other descriptor is
## closed before `exec`, so the client, and the server it may start, hold
## nothing of the caller's. The caller waits for the client process to exit,
## not for end-of-file, then reads the file. A server left running keeps at
## most its own copy of that file, which nobody waits on.
##
## POSIX only (Linux and macOS, the hosts the Android launcher runs on).

when defined(posix):
  import std/[os, posix, strutils, tempfiles]

  const
    AdbBin* = "adb"
    AdbNotFoundExitCode* = 127
      ## The exit code `runAdb` reports when `adb` is not on `PATH`, the
      ## same code a shell reports for a command it cannot find.

  when defined(linux):
    const SysCloseRange = 436.clong
      ## `close_range(2)`, the same number on every Linux architecture (5.9
      ## and later; an older kernel answers ENOSYS and the loop below runs).
    proc syscall(number: clong): clong {.importc, header: "<unistd.h>", varargs.}

  proc closeDescriptorsFrom(first: cint) =
    ## Closes every descriptor numbered `first` or higher. Runs in the
    ## forked child before `exec`, so it calls only async-signal-safe
    ## functions and allocates nothing.
    when defined(linux):
      if syscall(SysCloseRange, first.cuint, high(cuint), 0.cuint) == 0:
        return
    var limit: RLimit
    var last = 4096.cint
    if getrlimit(RLIMIT_NOFILE, limit) == 0 and limit.rlim_cur > 0:
      last = cint(min(limit.rlim_cur.int, 65536))
    var fd = first
    while fd < last:
      discard posix.close(fd)
      inc fd

  proc runAdb*(args: openArray[string]): tuple[output: string, code: int] =
    ## Runs `adb args...` and returns what it wrote to stdout and stderr,
    ## together, with its exit code. Returns `AdbNotFoundExitCode` and no
    ## output when `adb` is not on `PATH`. Returns once the client exits,
    ## whether or not it started an adb server that keeps running.
    let exe = findExe(AdbBin)
    if exe.len == 0:
      return ("", AdbNotFoundExitCode)
    let (outFile, outPath) = createTempFile("isonim-adb-", ".out")
    defer:
      outFile.close()
      removeFile(outPath)
    let outFd = outFile.getOsFileHandle().cint
    let devNull = posix.open("/dev/null", O_RDONLY)
    if devNull < 0:
      raiseOSError(osLastError(), "cannot open /dev/null for adb")
    defer: discard posix.close(devNull)

    var argv = @[exe]
    for a in args: argv.add a
    let cargv = allocCStringArray(argv)
    defer: deallocCStringArray(cargv)
    let cexe = exe.cstring

    let pid = fork()
    if pid < 0:
      raiseOSError(osLastError(), "cannot fork to run adb")
    if pid == 0:
      if dup2(devNull, 0) < 0 or dup2(outFd, 1) < 0 or dup2(outFd, 2) < 0:
        exitnow(126)
      closeDescriptorsFrom(3)
      discard execv(cexe, cargv)
      exitnow(AdbNotFoundExitCode)

    var status: cint
    while waitpid(pid, status, 0) < 0:
      if errno != EINTR:
        raiseOSError(osLastError(), "cannot wait for adb")
    let code =
      if WIFEXITED(status): int(WEXITSTATUS(status))
      elif WIFSIGNALED(status): 128 + int(WTERMSIG(status))
      else: 1
    (readFile(outPath), code)

  proc parseAdbDevices*(output: string): int =
    ## The number of devices `adb devices` lists in the `device` state
    ## (attached and authorised; `offline` and `unauthorized` do not count).
    for line in output.splitLines:
      let parts = line.splitWhitespace()
      if parts.len >= 2 and parts[1] == "device":
        inc result

  proc adbDeviceCount*(): int =
    ## The number of Android devices `adb devices` reports in the `device`
    ## state; 0 when adb is missing or fails. Returns whether or not an adb
    ## server was already running (one is started when none is).
    try:
      let (output, code) = runAdb(["devices"])
      if code != 0:
        return 0
      parseAdbDevices(output)
    except CatchableError:
      0
