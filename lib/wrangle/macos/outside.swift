import Darwin

// outside PROGRAM ARGS…: becomes PROGRAM, answerable to macOS for itself, so without the permissions (Accessibility,
// Screen Recording) of the app this was started from. Same process, group and files. Wrangle Voice runs pi and the
// agents' relay through it. If macOS will not do it, nothing runs.
@_silgen_name("responsibility_spawnattrs_setdisclaim")
func disclaim(_ attributes: UnsafeMutablePointer<posix_spawnattr_t?>, _ on: Int32) -> Int32

func fail(_ why: String) -> Never {
    fputs("outside: \(why)\n", stderr)
    exit(126)
}

let command = Array(CommandLine.arguments.dropFirst())
guard let program = command.first else { fail("no program") }
var attributes: posix_spawnattr_t?
guard posix_spawnattr_init(&attributes) == 0,
      posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_SETEXEC)) == 0,
      disclaim(&attributes, 1) == 0 else { fail("cannot give up the app's permissions") }
var arguments = command.map { strdup($0) } + [nil]
let error = posix_spawn(nil, program, nil, &attributes, &arguments, environ)
fail("\(program): \(String(cString: strerror(error)))")
