///|
async fn cmd_init(args : ArrayView[String]) -> Int32 {
  let mut out_path = "moond.json"
  let mut force = false
  for arg in args {
    if arg == "--force" || arg == "-f" {
      force = true
    } else if !arg.has_prefix("-") {
      out_path = arg
    }
  }
  if !force && @fs.exists(out_path) {
    eprintln(
      "[moond] error: '\{out_path}' already exists (pass --force to overwrite)",
    )
    return 1
  }
  let template =
    #|{
    #|  "$schema": "https://raw.githubusercontent.com/wsafight/moond/main/schema/moond.schema.json",
    #|  "apps": [
    #|    {
    #|      "name": "api",
    #|      "cmd": "./_build/native/release/build/main/main.exe",
    #|      "args": [],
    #|      "cwd": ".",
    #|      "instances": 2,
    #|      "proxy_port": 8080,
    #|      "proxy_base_port": 18080,
    #|      "health_url": "http://127.0.0.1:8080/health",
    #|      "max_memory_restart": "512M",
    #|      "max_restarts": 15,
    #|      "restart_delay_ms": 1000,
    #|      "min_uptime_ms": 10000,
    #|      "log_compress": true,
    #|      "env": {
    #|        "APP_ENV": "development"
    #|      },
    #|      "env_production": {
    #|        "APP_ENV": "production"
    #|      }
    #|    }
    #|  ]
    #|}
    #|
  let ok = try {
    @fs.write_text(out_path, template, create_mode=@fs.CreateOrTruncate)
    true
  } catch {
    e => {
      eprintln("[moond] error: failed to write '\{out_path}': \{e}")
      false
    }
  }
  if ok {
    println("[moond] initialized '\{out_path}'")
    0
  } else {
    1
  }
}

///|
async fn cmd_self_update(exe_path : String) -> Int32 {
  let platform = @sys.platform_name()
  if platform != "macos" && platform != "linux" {
    eprintln(
      "[moond] self-update is currently supported on macOS and Linux; please download from GitHub Releases.",
    )
    return 1
  }
  let real_exe = resolve_exe_path(exe_path)
  let mut install_dir = "/usr/local/bin"
  let mut last_slash = -1
  for i = 0; i < real_exe.length(); i = i + 1 {
    if real_exe[i] == '/' {
      last_slash = i
    }
  }
  if last_slash > 0 {
    install_dir = real_exe[:last_slash].to_owned()
  }
  let script_url = "https://raw.githubusercontent.com/wsafight/moond/main/scripts/install.sh"
  let env : Map[String, String] = Map([])
  env["MOOND_INSTALL_DIR"] = install_dir
  println("[moond] checking latest release and updating in \{install_dir}...")
  let ok = try {
    ignore(
      @process.run(
        "/bin/sh",
        ["-c", "curl -fsSL \{script_url} | sh"],
        extra_env=env,
        inherit_env=true,
      ),
    )
    true
  } catch {
    e => {
      eprintln("[moond] error: self-update failed: \{e}")
      false
    }
  }
  if ok {
    0
  } else {
    1
  }
}
