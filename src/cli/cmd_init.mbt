///|
async fn cmd_init(args : ArrayView[String]) -> Int32 {
  let mut out_path = "moond.json"
  let mut force = false
  let mut path_set = false
  let mut options_done = false
  for arg in args {
    if !options_done && arg == "--" {
      options_done = true
    } else if !options_done && (arg == "--force" || arg == "-f") {
      force = true
    } else if !options_done && arg.has_prefix("-") && arg != "-" {
      eprintln("[moond] error: unknown option '\{arg}' for init")
      return 1
    } else if path_set {
      eprintln("[moond] error: unexpected argument '\{arg}'")
      return 1
    } else {
      out_path = arg
      path_set = true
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
async fn remove_self_update_script(path : String) -> Unit {
  ignore(@fs.remove(path, allow_missing=true)) catch {
    _ => ()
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

  let script_path = match
    (try {
      let result = @process.run("mktemp", [], stdout=Collect, stderr=Collect)
      if result.exit_code != 0 {
        eprintln(
          "[moond] error: mktemp failed with exit code \{result.exit_code}",
        )
        None
      } else {
        let path = result.stdout_text().trim().to_owned()
        if path.length() == 0 {
          eprintln("[moond] error: mktemp returned an empty path")
          None
        } else {
          Some(path)
        }
      }
    } catch {
      e => {
        eprintln("[moond] error: failed to run mktemp: \{e}")
        None
      }
    }) {
    Some(path) => path
    None => return 1
  }

  let mut exit_code = 0
  let curl_check = Some(
    @process.run("curl", ["--version"], stdout=Collect, stderr=Collect),
  ) catch {
    e => {
      eprintln(
        "[moond] error: curl is required for self-update but could not be started: \{e}",
      )
      None
    }
  }
  match curl_check {
    None => exit_code = 1
    Some(result) if result.exit_code != 0 => {
      eprintln(
        "[moond] error: curl --version failed with exit code \{result.exit_code}",
      )
      exit_code = 1
    }
    Some(_) => {
      let download = Some(
        @process.run(
          "curl",
          ["-fsSL", script_url, "-o", script_path],
          inherit_env=true,
        ),
      ) catch {
        e => {
          eprintln("[moond] error: failed to start curl download: \{e}")
          None
        }
      }
      match download {
        None => exit_code = 1
        Some(result) if result.exit_code != 0 => {
          eprintln(
            "[moond] error: failed to download install script; curl exited with code \{result.exit_code}",
          )
          exit_code = 1
        }
        Some(_) => {
          let script_size = @fs.file_size(script_path) catch { _ => 0L }
          if script_size <= 0L {
            eprintln(
              "[moond] error: downloaded install script is missing or empty: \{script_path}",
            )
            exit_code = 1
          } else {
            let update = Some(
              @process.run(
                "/bin/sh",
                [script_path],
                extra_env=env,
                inherit_env=true,
              ),
            ) catch {
              e => {
                eprintln(
                  "[moond] error: failed to start the install script with /bin/sh: \{e}",
                )
                None
              }
            }
            match update {
              None => exit_code = 1
              Some(result) if result.exit_code != 0 => {
                eprintln(
                  "[moond] error: install script failed with exit code \{result.exit_code}",
                )
                exit_code = result.exit_code
              }
              Some(_) => println("[moond] self-update completed successfully.")
            }
          }
        }
      }
    }
  }

  remove_self_update_script(script_path)
  exit_code
}
