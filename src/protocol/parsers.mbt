///|
fn json_str_or(
  obj : Map[String, Json],
  key : String,
  default : String,
) -> String raise {
  match obj.get(key) {
    None => default
    Some(String(s)) => s
    Some(_) => fail("config field '\{key}' must be a string")
  }
}

///|
fn json_all_digits(text : String) -> Bool {
  if text.length() == 0 {
    return false
  }
  for i = 0; i < text.length(); i = i + 1 {
    let ch = text[i].to_int()
    if ch < '0'.to_int() || ch > '9'.to_int() {
      return false
    }
  }
  true
}

///|
/// Decode a JSON number from its original decimal text without a Double
/// round trip. Integral decimal and exponent spellings are supported exactly;
/// fractional values and values outside Int64 are rejected.
fn parse_json_int64_repr(raw : String) -> Int64? {
  if raw.length() == 0 {
    return None
  }
  let negative = raw[0].to_int() == '-'.to_int()
  let unsigned = if negative { raw[1:].to_owned() } else { raw }
  if unsigned.length() == 0 ||
    unsigned[0].to_int() == '-'.to_int() ||
    unsigned[0].to_int() == '+'.to_int() {
    return None
  }

  let mut exponent : Int64 = 0L
  let mut mantissa = unsigned
  let mut exponent_at = unsigned.find("e")
  if exponent_at == None {
    exponent_at = unsigned.find("E")
  }
  match exponent_at {
    Some(index) => {
      mantissa = unsigned[:index].to_owned()
      let exponent_text = unsigned[index + 1:].to_owned()
      let digits_start = if exponent_text.length() > 0 &&
        (
          exponent_text[0].to_int() == '+'.to_int() ||
          exponent_text[0].to_int() == '-'.to_int()
        ) {
        1
      } else {
        0
      }
      if !json_all_digits(exponent_text[digits_start:].to_owned()) {
        return None
      }
      exponent = @string.parse_int64(exponent_text, radix=10) catch {
        _ => return None
      }
    }
    None => ()
  }

  let dot_at = mantissa.find(".")
  let (integer_part, fraction_part) : (String, String) = match dot_at {
    Some(index) => {
      if mantissa.find(".") != Some(index) ||
        mantissa.rev_find(".") != Some(index) {
        return None
      }
      (mantissa[:index].to_owned(), mantissa[index + 1:].to_owned())
    }
    None => (mantissa, "")
  }
  if !json_all_digits(integer_part) ||
    (dot_at != None && !json_all_digits(fraction_part)) {
    return None
  }
  let digits = integer_part + fraction_part
  let mut nonzero = false
  for i = 0; i < digits.length(); i = i + 1 {
    if digits[i].to_int() != '0'.to_int() {
      nonzero = true
    }
  }
  if !nonzero {
    return Some(0L)
  }

  let integer_digits = integer_part.length().to_int64()
  let fraction_digits = fraction_part.length().to_int64()
  // These bounds keep the subtraction below within Int64 while rejecting
  // exponents that necessarily produce too many integer digits or a fraction.
  if exponent > fraction_digits + 19L || exponent < -integer_digits {
    return None
  }
  let scale = exponent - fraction_digits
  let mut significant = digits
  if scale >= 0L {
    let mut first = 0
    while first < significant.length() &&
          significant[first].to_int() == '0'.to_int() {
      first = first + 1
    }
    significant = significant[first:].to_owned()
    if significant.length() > 19 {
      return None
    }
    let zero_count = scale.to_int()
    if significant.length() + zero_count > 19 {
      return None
    }
    if zero_count > 0 {
      significant = significant + "0".repeat(zero_count)
    }
  } else {
    let divisor_digits = (-scale).to_int()
    if divisor_digits > digits.length() {
      return None
    }
    let prefix_end = digits.length() - divisor_digits
    for i = prefix_end; i < digits.length(); i = i + 1 {
      if digits[i].to_int() != '0'.to_int() {
        return None
      }
    }
    significant = digits[:prefix_end].to_owned()
  }

  let mut first = 0
  while first < significant.length() &&
        significant[first].to_int() == '0'.to_int() {
    first = first + 1
  }
  significant = significant[first:].to_owned()
  if significant.length() == 0 {
    return Some(0L)
  }
  let signed = if negative { "-" + significant } else { significant }
  Some(@string.parse_int64(signed, radix=10) catch { _ => return None })
}

///|
fn json_number_int64(obj : Map[String, Json], key : String) -> Int64 raise {
  match obj.get(key) {
    Some(Number(_, repr~)) =>
      match repr {
        Some(raw) =>
          match parse_json_int64_repr(raw) {
            Some(value) => value
            None => fail("config field '\{key}' must be an integer")
          }
        None => fail("config field '\{key}' must have its original number text")
      }
    Some(_) => fail("config field '\{key}' must be an integer")
    None => fail("internal error: missing numeric config field '\{key}'")
  }
}

///|
fn json_int_or(
  obj : Map[String, Json],
  key : String,
  default : Int32,
) -> Int32 raise {
  if obj.get(key) == None {
    return default
  }
  let value = json_number_int64(obj, key)
  if value < -2147483648L || value > 2147483647L {
    fail("config field '\{key}' must be an integer in the Int32 range")
  }
  value.to_int()
}

///|
fn json_int64_or(
  obj : Map[String, Json],
  key : String,
  default : Int64,
) -> Int64 raise {
  if obj.get(key) == None {
    default
  } else {
    json_number_int64(obj, key)
  }
}

///|
fn json_str_array_or(
  obj : Map[String, Json],
  key : String,
) -> Array[String] raise {
  let res : Array[String] = []
  match obj.get(key) {
    None => ()
    Some(Array(items)) =>
      for item in items {
        match item {
          String(s) => res.push(s)
          _ => fail("config field '\{key}' must be an array of strings")
        }
      }
    Some(_) => fail("config field '\{key}' must be an array of strings")
  }
  res
}

///|
fn json_env_map_or(
  obj : Map[String, Json],
  key : String,
) -> Map[String, String] raise {
  let res : Map[String, String] = Map([])
  match obj.get(key) {
    None => ()
    Some(Object(map)) =>
      for k, v in map {
        match v {
          String(s) => res[k] = s
          _ => fail("config field '\{key}.\{k}' must be a string")
        }
      }
    Some(_) =>
      fail("config field '\{key}' must be an object with string values")
  }
  res
}

///|
fn json_bool_or(
  obj : Map[String, Json],
  key : String,
  default : Bool,
) -> Bool raise {
  match obj.get(key) {
    None => default
    Some(True) => true
    Some(False) => false
    Some(_) => fail("config field '\{key}' must be a boolean")
  }
}

///|
/// Parse human-readable memory size like "512M", "512MB", "1G", "256K", or raw bytes.
pub fn parse_memory_bytes(raw : String) -> Int64? {
  let s = raw.trim().to_owned()
  if s.length() == 0 {
    return None
  }
  let upper = s.to_upper()
  let (num_str, mult) : (String, Int64) = if upper.has_suffix("GB") {
    (upper[:upper.length() - 2].to_owned(), 1024L * 1024L * 1024L)
  } else if upper.has_suffix("G") {
    (upper[:upper.length() - 1].to_owned(), 1024L * 1024L * 1024L)
  } else if upper.has_suffix("MB") {
    (upper[:upper.length() - 2].to_owned(), 1024L * 1024L)
  } else if upper.has_suffix("M") {
    (upper[:upper.length() - 1].to_owned(), 1024L * 1024L)
  } else if upper.has_suffix("KB") {
    (upper[:upper.length() - 2].to_owned(), 1024L)
  } else if upper.has_suffix("K") {
    (upper[:upper.length() - 1].to_owned(), 1024L)
  } else if upper.has_suffix("B") {
    (upper[:upper.length() - 1].to_owned(), 1L)
  } else {
    (upper, 1L)
  }
  let number_text = num_str.trim().to_owned()
  if number_text.has_prefix("-") {
    return None
  }
  let n = @string.parse_int64(number_text) catch { _ => return None }
  if n < 0L || n > 0x7fffffffffffffffL / mult {
    None
  } else {
    Some(n * mult)
  }
}

///|
/// Parse target selector such as "api", "all", or "api:0" into (app_name, optional_instance_id).
pub fn parse_target(target : String) -> (String, Int32?) {
  match target.rev_find(":") {
    Some(idx) if idx > 0 && idx + 1 < target.length() => {
      let id_part = target[idx + 1:].to_owned()
      let parsed_id : Int32? = Some(@string.parse_int(id_part)) catch {
        _ => None
      }
      match parsed_id {
        Some(id) if id >= 0 => (target[:idx].to_owned(), Some(id))
        _ => (target, None)
      }
    }
    _ => (target, None)
  }
}

///|
fn cron_expression_fields(expr : String) -> Array[String] {
  let fields : Array[String] = []
  let mut start = -1
  for i = 0; i < expr.length(); i = i + 1 {
    let ch = expr[i].to_int()
    let whitespace = ch == ' '.to_int() ||
      ch == '\t'.to_int() ||
      ch == '\n'.to_int() ||
      ch == '\r'.to_int()
    if whitespace {
      if start >= 0 {
        fields.push(expr[start:i].to_owned())
        start = -1
      }
    } else if start < 0 {
      start = i
    }
  }
  if start >= 0 {
    fields.push(expr[start:].to_owned())
  }
  fields
}

///|
fn parse_cron_number(raw : String) -> Int32? {
  if raw.length() == 0 {
    return None
  }
  for i = 0; i < raw.length(); i = i + 1 {
    let ch = raw[i].to_int()
    if ch < '0'.to_int() || ch > '9'.to_int() {
      return None
    }
  }
  let value = @string.parse_int(raw) catch { _ => return None }
  Some(value)
}

///|
fn validate_cron_field(
  field : String,
  min_value : Int32,
  max_value : Int32,
  label : String,
) -> String? {
  if field.length() == 0 {
    return Some("invalid cron \{label} field: empty value")
  }
  for part_view in field.split(",") {
    let part = part_view.to_owned()
    if part.length() == 0 {
      return Some("invalid cron \{label} field: empty list item")
    }
    let slash = part.find("/")
    let range_part = match slash {
      Some(index) => {
        if index == 0 ||
          index + 1 >= part.length() ||
          part.rev_find("/") != Some(index) {
          return Some("invalid cron \{label} step in '\{part}'")
        }
        match parse_cron_number(part[index + 1:].to_owned()) {
          Some(step) if step > 0 => ()
          _ => return Some("invalid cron \{label} step in '\{part}'")
        }
        part[:index].to_owned()
      }
      None => part
    }
    if range_part == "*" {
      continue
    }
    if range_part.find("-") is Some(dash) {
      if dash <= 0 ||
        dash + 1 >= range_part.length() ||
        range_part.rev_find("-") != Some(dash) {
        return Some("invalid cron \{label} range '\{range_part}'")
      }
      let lo = match parse_cron_number(range_part[:dash].to_owned()) {
        Some(value) => value
        None => return Some("invalid cron \{label} range '\{range_part}'")
      }
      let hi = match parse_cron_number(range_part[dash + 1:].to_owned()) {
        Some(value) => value
        None => return Some("invalid cron \{label} range '\{range_part}'")
      }
      if lo < min_value || hi > max_value || lo > hi {
        return Some(
          "cron \{label} values must be in \{min_value}..\{max_value} and ranges must be ascending",
        )
      }
    } else {
      if slash != None {
        return Some(
          "invalid cron \{label} value '\{range_part}': stepped values require '*' or a-b",
        )
      }
      let value = match parse_cron_number(range_part) {
        Some(value) => value
        None => return Some("invalid cron \{label} value '\{range_part}'")
      }
      if value < min_value || value > max_value {
        return Some("cron \{label} value must be in \{min_value}..\{max_value}")
      }
    }
  }
  None
}

///|
/// Validate the supported five-field cron subset. An empty expression is
/// valid and disables scheduled restarts.
pub fn validate_cron(expr : String) -> String? {
  if expr.trim().to_owned().length() == 0 {
    return None
  }
  let fields = cron_expression_fields(expr)
  if fields.length() != 5 {
    return Some("cron expression must contain exactly 5 fields")
  }
  let names = ["minute", "hour", "day-of-month", "month", "day-of-week"]
  let minimums = [0, 0, 1, 1, 0]
  let maximums = [59, 23, 31, 12, 7]
  for index = 0; index < 5; index = index + 1 {
    match
      validate_cron_field(
        fields[index],
        minimums[index],
        maximums[index],
        names[index],
      ) {
      Some(error) => return Some(error)
      None => ()
    }
  }
  None
}

///|
fn cron_field_matches(
  field : String,
  value : Int32,
  min_value : Int32,
  max_value : Int32,
) -> Bool {
  if value < min_value || value > max_value {
    return false
  }
  if field == "*" {
    return true
  }
  for part_view in field.split(",") {
    let part = part_view.to_owned()
    let (range_part, step) : (String, Int32) = match part.find("/") {
      Some(slash_idx) => {
        let parsed_step = parse_cron_number(part[slash_idx + 1:].to_owned())
        match parsed_step {
          Some(step) if step > 0 => (part[:slash_idx].to_owned(), step)
          _ => continue
        }
      }
      None => (part, 1)
    }
    if range_part == "*" {
      if (value - min_value) % step == 0 {
        return true
      }
      continue
    }
    match range_part.find("-") {
      Some(dash_idx) => {
        let lo = match parse_cron_number(range_part[:dash_idx].to_owned()) {
          Some(value) => value
          None => continue
        }
        let hi = match parse_cron_number(range_part[dash_idx + 1:].to_owned()) {
          Some(value) => value
          None => continue
        }
        if value >= lo && value <= hi && (value - lo) % step == 0 {
          return true
        }
      }
      None => {
        let exact = match parse_cron_number(range_part) {
          Some(value) => value
          None => continue
        }
        if exact == value {
          return true
        }
      }
    }
  }
  false
}

///|
/// Match a standard 5-field cron expression ("min hour dom month dow").
pub fn cron_matches(
  expr : String,
  minute : Int32,
  hour : Int32,
  dom : Int32,
  month : Int32,
  dow : Int32,
) -> Bool {
  if validate_cron(expr) is Some(_) {
    return false
  }
  let parts = cron_expression_fields(expr)
  if parts.length() != 5 {
    return false
  }
  let dom_matches = cron_field_matches(parts[2], dom, 1, 31)
  let dow_matches = if dow == 0 || dow == 7 {
    cron_field_matches(parts[4], 0, 0, 7) ||
    cron_field_matches(parts[4], 7, 0, 7)
  } else {
    cron_field_matches(parts[4], dow, 0, 7)
  }
  let day_matches = if parts[2] != "*" && parts[4] != "*" {
    // Vixie cron uses OR semantics when both day fields are restricted.
    dom_matches || dow_matches
  } else {
    dom_matches && dow_matches
  }
  cron_field_matches(parts[0], minute, 0, 59) &&
  cron_field_matches(parts[1], hour, 0, 23) &&
  cron_field_matches(parts[3], month, 1, 12) &&
  day_matches
}

///|
/// Validate ranges and relationships for a start request before it reaches
/// process supervision. Returns a human-readable error on failure.
pub fn validate_start_request(req : StartRequest) -> String? {
  match validate_app_name(req.name) {
    Some(error) => return Some(error)
    None => ()
  }
  if req.instances < 1 {
    return Some("instances must be >= 1")
  }
  if req.max_restarts < 0 {
    return Some("max_restarts must be >= 0")
  }
  if req.restart_delay_ms < 0 {
    return Some("restart_delay_ms must be >= 0")
  }
  if req.min_uptime_ms < 0L {
    return Some("min_uptime_ms must be >= 0")
  }
  if req.max_log_bytes < 0L {
    return Some("max_log_bytes must be >= 0")
  }
  if req.watch_delay_ms < 0 {
    return Some("watch_delay_ms must be >= 0")
  }
  if req.kill_timeout_ms < 0 {
    return Some("kill_timeout_ms must be >= 0")
  }
  if req.max_memory_bytes < 0L {
    return Some("max_memory_bytes must be >= 0")
  }
  if req.health_interval_ms < 100 {
    return Some("health_interval_ms must be >= 100")
  }
  if req.health_retries < 1 {
    return Some("health_retries must be >= 1")
  }
  if req.log_retain < 1 {
    return Some("log_retain must be >= 1")
  }
  if req.proxy_port < 0 || req.proxy_port > 65535 {
    return Some("proxy_port must be in 0..65535")
  }
  if req.proxy_base_port < 0 || req.proxy_base_port > 65535 {
    return Some("proxy_base_port must be in 0..65535")
  }
  if req.proxy_max_conns < 0 {
    return Some("proxy_max_conns must be >= 0")
  }
  if req.proxy_idle_ms < 0 {
    return Some("proxy_idle_ms must be >= 0")
  }
  if req.drain_timeout_ms < 0 {
    return Some("drain_timeout_ms must be >= 0")
  }
  if req.proxy_port > 0 {
    let base = if req.proxy_base_port > 0 {
      req.proxy_base_port
    } else {
      req.proxy_port + 1
    }
    if base < 1 || base > 65535 {
      return Some("proxy worker base port must be in 1..65535")
    }
    let last_port = base.to_int64() + req.instances.to_int64() - 1L
    if last_port > 65535L {
      return Some(
        "proxy worker port range exceeds 65535; reduce instances or set proxy_base_port",
      )
    }
  }
  match validate_cron(req.cron_restart) {
    Some(error) => return Some("invalid cron_restart: \{error}")
    None => ()
  }
  None
}

///|
fn json_memory_bytes_or(obj : Map[String, Json], key : String) -> Int64 raise {
  match obj.get(key) {
    None => 0L
    Some(String(raw)) =>
      match parse_memory_bytes(raw) {
        Some(bytes) => bytes
        None => fail("config field '\{key}' has invalid memory size '\{raw}'")
      }
    Some(Number(_, repr~)) => {
      let raw = match repr {
        Some(raw) => raw
        None => fail("config field '\{key}' must have its original number text")
      }
      match parse_json_int64_repr(raw) {
        Some(value) => value
        None => fail("config field '\{key}' must be a byte count integer")
      }
    }
    Some(_) =>
      fail("config field '\{key}' must be a memory size string or an integer")
  }
}

///|
fn json_watch_paths(
  obj : Map[String, Json],
  default_target : String,
) -> Array[String] raise {
  match obj.get("watch") {
    None => []
    Some(True) => [default_target]
    Some(False) => []
    Some(String(s)) if s.length() > 0 => [s]
    Some(String(_)) => []
    Some(Array(items)) => {
      let res : Array[String] = []
      for item in items {
        match item {
          String(s) if s.length() > 0 => res.push(s)
          String(_) => ()
          _ => fail("config field 'watch' must contain only strings")
        }
      }
      res
    }
    Some(_) =>
      fail(
        "config field 'watch' must be a boolean, string, or array of strings",
      )
  }
}

///|
/// Parse a declarative moond.json config file into StartRequest list.
/// Supports optional fields, watch configuration, and `env_<profile>` overrides.
pub fn parse_config_json(
  text : String,
  default_cwd : String,
  env_profile~ : String = "",
) -> Array[StartRequest] raise {
  let root = @json.parse(text, preserve_number_repr=true)
  let apps_json : Array[Json] = match root {
    Object(obj) =>
      match obj.get("apps") {
        Some(Array(arr)) => arr
        _ => fail("config json must contain an 'apps' array")
      }
    Array(arr) => arr
    _ => fail("config json must be an object with 'apps' or an array")
  }
  let reqs : Array[StartRequest] = []
  let seen_names : Map[String, Bool] = Map([])
  let base_cwd = if is_absolute_path(default_cwd) {
    default_cwd
  } else {
    let caller_cwd = @env.current_dir().unwrap_or(".")
    resolve_cwd(caller_cwd, default_cwd)
  }
  for item in apps_json {
    match item {
      Object(obj) => {
        let name = json_str_or(obj, "name", "")
        let cmd = json_str_or(obj, "cmd", "")
        if cmd.length() == 0 {
          fail("app entry missing 'cmd'")
        }
        let resolved_name = if name.length() > 0 {
          name
        } else {
          command_basename(cmd)
        }
        if seen_names.get(resolved_name) is Some(_) {
          fail("duplicate app name '\{resolved_name}' in config")
        }
        seen_names[resolved_name] = true
        let configured_cwd = json_str_or(obj, "cwd", base_cwd)
        let cwd = resolve_cwd(base_cwd, configured_cwd)
        let env = json_env_map_or(obj, "env")
        if env_profile.length() > 0 {
          let profile_env = json_env_map_or(obj, "env_\{env_profile}")
          for k, v in profile_env {
            env[k] = v
          }
        }
        let restart_memory = json_memory_bytes_or(obj, "max_memory_restart")
        let bytes_memory = json_memory_bytes_or(obj, "max_memory_bytes")
        // Presence, rather than nonzero value, decides precedence so an
        // explicit zero disables a concurrently configured byte limit.
        let max_memory_bytes = match obj.get("max_memory_restart") {
          Some(_) => restart_memory
          None => bytes_memory
        }
        let req : StartRequest = {
          name: resolved_name,
          cmd,
          args: json_str_array_or(obj, "args"),
          cwd,
          env,
          instances: json_int_or(obj, "instances", 1),
          max_restarts: json_int_or(obj, "max_restarts", DEFAULT_MAX_RESTARTS),
          restart_delay_ms: json_int_or(
            obj,
            "restart_delay_ms",
            DEFAULT_RESTART_DELAY_MS,
          ),
          min_uptime_ms: json_int64_or(
            obj,
            "min_uptime_ms",
            DEFAULT_MIN_UPTIME_MS,
          ),
          max_log_bytes: json_int64_or(
            obj,
            "max_log_bytes",
            DEFAULT_MAX_LOG_BYTES,
          ),
          watch: json_watch_paths(obj, cwd),
          ignore_watch: json_str_array_or(obj, "ignore_watch"),
          watch_delay_ms: json_int_or(
            obj,
            "watch_delay_ms",
            DEFAULT_WATCH_DELAY_MS,
          ),
          kill_timeout_ms: json_int_or(
            obj,
            "kill_timeout_ms",
            DEFAULT_KILL_TIMEOUT_MS,
          ),
          max_memory_bytes,
          cron_restart: json_str_or(obj, "cron_restart", ""),
          health_url: json_str_or(obj, "health_url", ""),
          health_tcp: json_str_or(obj, "health_tcp", ""),
          health_interval_ms: json_int_or(
            obj,
            "health_interval_ms",
            DEFAULT_HEALTH_INTERVAL_MS,
          ),
          health_retries: json_int_or(
            obj,
            "health_retries",
            DEFAULT_HEALTH_RETRIES,
          ),
          log_retain: json_int_or(obj, "log_retain", DEFAULT_LOG_RETAIN),
          merge_logs: json_bool_or(obj, "merge_logs", false),
          log_time: json_bool_or(
            obj,
            "log_time",
            json_bool_or(obj, "time", false),
          ),
          log_compress: json_bool_or(obj, "log_compress", false),
          proxy_port: json_int_or(obj, "proxy_port", 0),
          proxy_base_port: json_int_or(obj, "proxy_base_port", 0),
          proxy_max_conns: json_int_or(obj, "proxy_max_conns", 0),
          proxy_idle_ms: json_int_or(
            obj,
            "proxy_idle_ms",
            DEFAULT_PROXY_IDLE_MS,
          ),
          drain_timeout_ms: json_int_or(
            obj,
            "drain_timeout_ms",
            DEFAULT_DRAIN_TIMEOUT_MS,
          ),
          wait_ready: json_bool_or(obj, "wait_ready", false),
          webhook_url: json_str_or(obj, "webhook_url", ""),
          alert_cmd: json_str_or(obj, "alert_cmd", ""),
        }
        match validate_start_request(req) {
          Some(error) => fail("app '\{resolved_name}': \{error}")
          None => ()
        }
        reqs.push(req)
      }
      _ => fail("each entry in 'apps' must be a JSON object")
    }
  }
  reqs
}
