## editor/backends/adb_exec.nim — run an `adb` command and capture its
## output without handing a pipe to the adb server.
##
## The first `adb` command on a host with no adb server running starts one:
## the client forks a long-lived `adb fork-server server` daemon that keeps
## running after the client exits, holding every descriptor it inherited.
## Run through `osproc` with its output on a pipe, the daemon holds the write
## end of that pipe, so the read of the client's output never sees
## end-of-file and the caller blocks for as long as the daemon runs. Nim's
## `osproc` also leaves the pipes it creates for other children inheritable,
## so the daemon holds those too: the stdout of a launcher a test spawned
## earlier, which the test then waits on forever. A `just test` run on a host
## without a device sat for about fourteen minutes after the Android tests
## had finished, until the server was killed by hand, and the Android
## launcher hung in `launchActivity` before it bound its port.
##
## `runAdb` therefore runs the client in a child whose stdin is `/dev/null`,
## whose stdout and stderr go to a temporary file rather than a pipe, and
## whose every other descriptor is marked close-on-exec. A server it starts
## inherits nothing anyone waits on, and the output is read from the file
## once the client has exited. Every `adb` command the launcher and its tests
## run goes through it, so whichever of them happens to start the server,
## and however often a server is restarted, no read can be left waiting on
## the daemon.
##
## POSIX only (`fork`, `execvp`, `/dev/fd`), like the Android launcher.

when defined(posix):
  import std/[monotimes, os, posix, strutils]

  const AdbBin = "adb"

  proc openDescriptors(): seq[cint] =
    ## The descriptors above stderr this process has open, from `/dev/fd`
    ## (Linux and macOS alike). Listed before forking: the child only marks
    ## them, which is async-signal-safe, where reading a directory is not.
    for kind, path in walkDir("/dev/fd"):
      try:
        let fd = parseInt(path.extractFilename)
        if fd > 2: result.add cint(fd)
      except ValueError:
        discard

  proc runAdb*(args: openArray[string]): tuple[output: string, code: int] =
    ## Run `adb <args>` and return its combined stdout and stderr and its
    ## exit code: 127 when `adb` cannot be executed, 128 + the signal when it
    ## is killed by one. Raises `OSError` when the capture file or the child
    ## cannot be created.
    let outPath = getTempDir() / ("isonim-adb-" & $getCurrentProcessId() &
                                  "-" & $getMonoTime().ticks & ".out")
    let outFd = posix.open(outPath.cstring, O_RDWR or O_CREAT or O_TRUNC,
                           Mode(0o600))
    if outFd < 0:
      raiseOSError(osLastError(), "cannot create " & outPath)
    defer:
      discard posix.close(outFd)
      try: removeFile(outPath)
      except OSError: discard
    let devNull = posix.open("/dev/null", O_RDONLY)
    if devNull < 0:
      raiseOSError(osLastError(), "cannot open /dev/null")
    defer: discard posix.close(devNull)

    let inherited = openDescriptors()
    var argv = @[AdbBin]
    for a in args: argv.add a
    let cargv = allocCStringArray(argv)
    defer: deallocCStringArray(cargv)

    let pid = fork()
    if pid < 0:
      raiseOSError(osLastError(), "cannot fork to run adb")
    if pid == 0:
      # The child: only async-signal-safe calls until `execvp`.
      discard dup2(devNull, 0)
      discard dup2(outFd, 1)
      discard dup2(outFd, 2)
      for fd in inherited:
        discard fcntl(fd, F_SETFD, FD_CLOEXEC)
      discard execvp(AdbBin, cargv)
      exitnow(127)

    var status: cint
    while waitpid(pid, status, 0) < 0:
      if osLastError() != OSErrorCode(EINTR):
        raiseOSError(osLastError(), "waitpid on adb")
    result.code =
      if WIFEXITED(status): int(WEXITSTATUS(status))
      elif WIFSIGNALED(status): 128 + int(WTERMSIG(status))
      else: 1
    result.output = readFile(outPath)
