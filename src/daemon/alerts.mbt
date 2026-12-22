///|
fn prom_escape(s : String) -> String {
  let sb = StringBuilder()
  for ch in s {
    if ch == '\\' {
      sb.write_string("\\\\")
    } else if ch == '"' {
      sb.write_string("\\\"")
    } else if ch == '\n' {
      sb.write_string("\\n")
    } else {
      sb.write_char(ch)
    }
  }
  sb.to_string()
}

///|
fn format_prometheus_metrics(apps : Array[@protocol.AppInfo]) -> String {
  let sb = StringBuilder()
  sb.write_string("# HELP moond_up Whether the moond daemon is running.\n")
  sb.write_string("# TYPE moond_up gauge\n")
  sb.write_string("moond_up 1\n")
  sb.write_string(
    "# HELP moond_apps_total Total number of managed applications.\n",
  )
  sb.write_string("# TYPE moond_apps_total gauge\n")
  sb.write_string("moond_apps_total \{apps.length()}\n")
  sb.write_string(
    "# HELP moond_instance_up Whether an instance is online (1) or not (0).\n",
  )
  sb.write_string("# TYPE moond_instance_up gauge\n")
  sb.write_string(
    "# HELP moond_instance_restarts_total Total restart count for an instance.\n",
  )
  sb.write_string("# TYPE moond_instance_restarts_total counter\n")
  sb.write_string(
    "# HELP moond_instance_memory_bytes Resident set size in bytes.\n",
  )
  sb.write_string("# TYPE moond_instance_memory_bytes gauge\n")
  sb.write_string(
    "# HELP moond_instance_cpu_percent Current CPU usage percentage.\n",
  )
  sb.write_string("# TYPE moond_instance_cpu_percent gauge\n")
  sb.write_string(
    "# HELP moond_instance_health Instance health (1=healthy, 0=unhealthy, -1=none).\n",
  )
  sb.write_string("# TYPE moond_instance_health gauge\n")
  sb.write_string(
    "# HELP moond_instance_active_connections Active TCP proxy connections.\n",
  )
  sb.write_string("# TYPE moond_instance_active_connections gauge\n")
  for app in apps {
    let app_lbl = prom_escape(app.name)
    for inst in app.instances {
      let labels = "app=\"\{app_lbl}\",id=\"\{inst.id}\""
      let up = if inst.status == "online" { 1 } else { 0 }
      let health = if inst.health_status == "healthy" {
        1
      } else if inst.health_status == "unhealthy" {
        0
      } else {
        -1
      }
      let cpu_whole = inst.cpu_tenths / 10
      let cpu_frac = inst.cpu_tenths % 10
      sb.write_string("moond_instance_up{\{labels}} \{up}\n")
      sb.write_string(
        "moond_instance_restarts_total{\{labels}} \{inst.restarts}\n",
      )
      sb.write_string(
        "moond_instance_memory_bytes{\{labels}} \{inst.rss_bytes}\n",
      )
      sb.write_string(
        "moond_instance_cpu_percent{\{labels}} \{cpu_whole}.\{cpu_frac}\n",
      )
      sb.write_string("moond_instance_health{\{labels}} \{health}\n")
      sb.write_string(
        "moond_instance_active_connections{\{labels}} \{inst.active_conns}\n",
      )
    }
  }
  sb.to_string()
}

///|
fn DaemonState::fire_alert(
  self : DaemonState,
  app : ManagedApp,
  inst_id : Int32,
  event : String,
  detail : String,
) -> Unit {
  if app.webhook_url.length() == 0 && app.alert_cmd.length() == 0 {
    return
  }
  let webhook = app.webhook_url
  let cmd = app.alert_cmd
  let app_name = app.name
  let ts = @async.now()
  self.group.spawn_bg(no_wait=true, allow_failure=true, async fn() {
    if webhook.length() > 0 {
      let payload : Map[String, Json] = Map([])
      payload["event"] = Json::string(event)
      payload["app"] = Json::string(app_name)
      payload["instance_id"] = Json::number(inst_id.to_double())
      payload["detail"] = Json::string(detail)
      payload["timestamp_ms"] = Json::number(ts.to_double())
      let json_payload = Json::object(payload)
      ignore(
        @async.with_timeout(3000, async fn() {
          ignore(@http.post_json(webhook, json_payload))
        }) catch {
          e =>
            eprintln(
              "[moond] alert webhook failed for '\{app_name}' event '\{event}': \{e}",
            )
        },
      )
    }
    if cmd.length() > 0 {
      let env : Map[String, String] = Map([])
      env["MOOND_EVENT"] = event
      env["MOOND_APP_NAME"] = app_name
      env["MOOND_INSTANCE_ID"] = "\{inst_id}"
      env["MOOND_DETAIL"] = detail
      let windows = @sys.platform_name() == "windows"
      let shell_program = if windows { "cmd.exe" } else { "/bin/sh" }
      let shell_args : Array[String] = if windows {
        ["/C", cmd]
      } else {
        ["-c", cmd]
      }
      let run_result : @process.ProcessResult? = Some(
        @async.with_timeout(5000, async fn() {
          @process.run(
            shell_program,
            shell_args,
            extra_env=env,
            inherit_env=true,
          )
        }),
      ) catch {
        e => {
          eprintln(
            "[moond] alert command failed to start or timed out for '\{app_name}' event '\{event}': \{e}",
          )
          None
        }
      }
      match run_result {
        Some(result) if result.exit_code != 0 =>
          eprintln(
            "[moond] alert command exited with code \{result.exit_code} for '\{app_name}' event '\{event}'",
          )
        _ => ()
      }
    }
  })
}
