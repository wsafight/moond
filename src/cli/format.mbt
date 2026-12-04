///|
fn basename(path : String) -> String {
  let parts : Array[String] = []
  for part in path.split("/") {
    let s = part.to_owned()
    if s.length() > 0 {
      parts.push(s)
    }
  }
  if parts.length() == 0 {
    "app"
  } else {
    parts[parts.length() - 1]
  }
}

///|
fn parse_kv(pair : String) -> (String, String)? {
  match pair.find("=") {
    None => None
    Some(idx) => {
      if idx <= 0 {
        return None
      }
      let key = pair[:idx].to_owned()
      let val = pair[idx + 1:].to_owned()
      Some((key, val))
    }
  }
}

///|
fn pad_right(s : String, width : Int32) -> String {
  if s.length() >= width {
    s
  } else {
    let buf = StringBuilder()
    buf.write_string(s)
    for i = s.length(); i < width; i = i + 1 {
      buf.write_char(' ')
    }
    buf.to_string()
  }
}

///|
fn format_uptime(now_ms : Int64, started_at : Int64, status : String) -> String {
  if status != "online" || started_at <= 0L || now_ms < started_at {
    return "-"
  }
  let secs = (now_ms - started_at) / 1000L
  if secs < 60L {
    "\{secs}s"
  } else if secs < 3600L {
    let m = secs / 60L
    let s = secs % 60L
    "\{m}m\{s}s"
  } else {
    let h = secs / 3600L
    let m = secs % 3600L / 60L
    "\{h}h\{m}m"
  }
}

///|
fn format_memory(rss_bytes : Int64) -> String {
  if rss_bytes <= 0L {
    return "-"
  }
  if rss_bytes < 1024L * 1024L {
    let kb = rss_bytes / 1024L
    "\{kb}KB"
  } else if rss_bytes < 1024L * 1024L * 1024L {
    let mb10 = rss_bytes * 10L / (1024L * 1024L)
    let whole = mb10 / 10L
    let frac = mb10 % 10L
    "\{whole}.\{frac}MB"
  } else {
    let gb10 = rss_bytes * 10L / (1024L * 1024L * 1024L)
    let whole = gb10 / 10L
    let frac = gb10 % 10L
    "\{whole}.\{frac}GB"
  }
}

///|
fn format_cpu(cpu_ms : Int64) -> String {
  if cpu_ms <= 0L {
    return "-"
  }
  if cpu_ms < 1000L {
    "\{cpu_ms}ms"
  } else {
    let sec10 = cpu_ms / 100L
    let whole = sec10 / 10L
    let frac = sec10 % 10L
    "\{whole}.\{frac}s"
  }
}

///|
fn format_cpu_pct(tenths : Int32, status : String) -> String {
  if status != "online" {
    return "-"
  }
  let whole = tenths / 10
  let frac = tenths % 10
  "\{whole}.\{frac}%"
}
