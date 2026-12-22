///|
fn print_help() -> Unit {
  println(
    (
      #|moond - Lightweight native process manager for MoonBit
      #|
      #|Usage:
      #|  moond start [options] <cmd> [args...]        Start and supervise an app
      #|  moond start <config.json> [--only <name>] [--env <profile>]
      #|                                               Start apps from moond.json
      #|  moond apply <config.json> [--only <name>] [--env <profile>] [--wait <ms>]
      #|                                               Start missing apps, reload existing (alias: startOrReload)
      #|  moond ls [--json]                            List managed apps and instances
      #|  moond monit [--once]                         Live terminal monitor (CPU%, RSS, health)
      #|  moond describe <name>                        Show detailed config and metrics
      #|  moond logs <name> [-n <lines>] [--err] [-f]  Show or follow app logs
      #|  moond flush [name|all]                       Truncate logs for one or all apps
      #|  moond stop <name|name:id|all|config.json> [--only <name>]
      #|                                               Gracefully stop app(s) or instance
      #|  moond restart <name|name:id|all|config.json> [--only <name>]
      #|                                               Restart app(s) or instance
      #|  moond reload <name|name:id|all|config.json> [--only <name>] [--wait <ms>]
      #|                                               Zero-downtime rolling reload
      #|  moond scale <name> <instances>               Dynamically scale instance count
      #|  moond delete <name|all|config.json> [--only <name>]
      #|                                               Stop and remove app(s)
      #|  moond save                                   Save running app list to state.json
      #|  moond resurrect                              Restore apps from state.json
      #|  moond startup [systemd|launchd]              Generate boot startup config
      #|  moond kill                                   Stop all apps and exit daemon
      #|  moond daemon [--detach]                      Run the daemon process
      #|  moond version                                Show version
      #|  moond help                                   Show this help
      #|
      #|Start options:
      #|  --name, -n <name>          App name (default: command basename)
      #|  -i, --instances <count>    Number of instances (default: 1)
      #|  -e, --env KEY=VAL          Set environment variable (repeatable)
      #|  --cwd <dir>                Working directory (default: current dir)
      #|  --max-restarts <count>     Max consecutive restarts (default: 15)
      #|  --restart-delay <ms>       Base backoff delay in ms (default: 1000)
      #|  --min-uptime <ms>          Uptime to reset crash counter (default: 10000)
      #|  --max-log-bytes <bytes>    Rotate log when >= bytes (default: 10485760)
      #|  --log-retain <count>       Rotated log backups to keep (default: 3)
      #|  --merge-logs               Merge stdout/stderr logs across instances
      #|  --time                     Prefix each log line with local timestamp
      #|  --kill-timeout <ms>        Graceful SIGTERM timeout in ms (default: 3000)
      #|  --max-memory-restart <sz>  Auto-restart when RSS exceeds size (e.g. 512M, 1G)
      #|  --cron-restart <expr>      5-field cron schedule for periodic rolling reload
      #|  --health-url <url>         HTTP GET health check probe URL
      #|  --health-tcp <host:port>   TCP connect health check probe address
      #|  --health-interval <ms>     Health check interval in ms (default: 5000)
      #|  --health-retries <count>   Consecutive failures before reload (default: 3)
      #|  --watch [path]             Watch file/dir changes and auto-reload (repeatable)
      #|  --ignore-watch <pattern>   Ignore matching watch paths (repeatable)
      #|  --watch-delay <ms>         Debounce delay before auto-reload (default: 500)
      #|  --proxy-port <port>        Built-in TCP reverse proxy port for multi-instance LB
      #|  --proxy-base-port <port>   First worker PORT for TCP proxy (default: proxy_port + 1)
      #|  --proxy-max-conns <count>  Max concurrent TCP proxy connections (0 = unlimited)
      #|  --proxy-idle-ms <ms>       TCP proxy connection idle timeout in ms (default: 60000)
      #|  --drain-timeout <ms>       Graceful proxy drain timeout during reload (default: 5000)
      #|  --wait-ready               Wait for worker POST /apps/ready signal during reload
      #|  --webhook-url <url>        HTTP POST webhook URL for crash/memory/health alerts
      #|  --alert-cmd <cmd>          Shell command triggered on crash/memory/health alerts
      #|  --log-compress             Gzip-compress rotated log archives asynchronously
      #|  --only <name>              Filter a single app when operating on moond.json
      #|  --                         Stop parsing moond options
      #|
      #|Environment:
      #|  MOOND_HOME                 State & logs directory (default: ~/.moond)
      #|  MOOND_PORT                 Daemon HTTP port (default: 19876)
    ),
  )
}

///|
pub async fn run() -> Unit {
  let all_args = @env.args()
  let exe_path = if all_args.length() > 0 { all_args[0] } else { "moond" }
  if all_args.length() < 2 {
    print_help()
    return
  }
  let subcmd = all_args[1]
  let rest = all_args[2:]
  let code = match subcmd {
    "__exec" => {
      @sys.exec_process(rest)
      127
    }
    "daemon" => {
      let detach = rest.length() > 0 && rest[0] == "--detach"
      @daemon.run_daemon(detach)
    }
    "start" => cmd_start(exe_path, rest)
    "apply" | "startOrReload" => cmd_apply(exe_path, rest)
    "ls" | "list" | "status" => cmd_ls(rest)
    "monit" | "top" => cmd_monit(rest)
    "metrics" => cmd_metrics()
    "init" => cmd_init(rest)
    "self-update" => cmd_self_update(exe_path)
    "describe" | "desc" | "info" => cmd_describe(rest)
    "logs" => cmd_logs(rest)
    "flush" => cmd_flush(rest)
    "stop" => cmd_simple_name_action("stop", "/apps/stop", rest)
    "restart" => cmd_simple_name_action("restart", "/apps/restart", rest)
    "reload" => cmd_reload(rest)
    "scale" => cmd_scale(rest)
    "delete" | "rm" => cmd_simple_name_action("delete", "/apps/delete", rest)
    "save" => cmd_save()
    "resurrect" => cmd_resurrect(exe_path)
    "startup" => cmd_startup(exe_path, rest)
    "kill" => cmd_kill()
    "version" | "--version" | "-v" => {
      println("moond \{@protocol.VERSION}")
      0
    }
    "help" | "--help" | "-h" => {
      print_help()
      0
    }
    _ => {
      eprintln("unknown command: \{subcmd}")
      print_help()
      1
    }
  }
  if code != 0 {
    @env.exit(code)
  }
}
