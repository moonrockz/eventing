///|
#external
priv type JsBroadcastChannel

///|
extern "js" fn js_broadcast_supported() -> Bool =
  #|() => typeof globalThis !== "undefined" && typeof globalThis.BroadcastChannel === "function"

///|
extern "js" fn js_open_broadcast_channel(
  name : String,
  on_message : (String) -> Unit,
) -> JsBroadcastChannel =
  #|(name, onMessage) => {
  #|  const ch = new globalThis.BroadcastChannel(name);
  #|  if (typeof ch.unref === "function") {
  #|    ch.unref();
  #|  }
  #|  ch.onmessage = (event) => {
  #|    if (event && typeof event.data === "string") {
  #|      try { onMessage(event.data); } catch (_) {}
  #|    }
  #|  };
  #|  return ch;
  #|}

///|
extern "js" fn js_post_broadcast(
  ch : JsBroadcastChannel,
  message : String,
) -> Unit =
  #|(ch, message) => {
  #|  try { ch.postMessage(message); } catch (_) {}
  #|}

///|
extern "js" fn js_close_broadcast(ch : JsBroadcastChannel) -> Unit =
  #|(ch) => {
  #|  try { ch.close(); } catch (_) {}
  #|}

///|
priv struct SubscriberEntry {
  id : Int32
  mut active : Bool
  callback : (@browser_core.QueueNotification) -> Unit
}

///|
priv struct BrowserBroadcastNotifier {
  database : @browser_core.BrowserDbName
  branch : @journal.Branch
  mut channel : JsBroadcastChannel?
  mut closed : Bool
  mut next_sub_id : Int32
  subscribers : Array[SubscriberEntry]
}

///|
fn BrowserBroadcastNotifier::new(
  database : @browser_core.BrowserDbName,
  branch : @journal.Branch,
  channel_name : @browser_core.BrowserChannelName?,
) -> BrowserBroadcastNotifier {
  let notifier : BrowserBroadcastNotifier = {
    database,
    branch,
    channel: None,
    closed: false,
    next_sub_id: 1,
    subscribers: [],
  }
  match channel_name {
    Some(name) if js_broadcast_supported() => {
      let ch = js_open_broadcast_channel(name.as_string(), raw => {
        if notifier.closed {
          return
        }
        match @browser_core.QueueNotification::parse_untrusted(raw) {
          Some(notif) if notif.database() == notifier.database &&
            notif.branch() == notifier.branch => notifier.deliver(notif)
          _ => ()
        }
      })
      notifier.channel = Some(ch)
    }
    _ => ()
  }
  notifier
}

///|
fn BrowserBroadcastNotifier::deliver(
  self : BrowserBroadcastNotifier,
  notification : @browser_core.QueueNotification,
) -> Unit {
  if self.closed {
    return
  }
  let snapshot : Array[SubscriberEntry] = []
  for entry in self.subscribers {
    if entry.active {
      snapshot.push(entry)
    }
  }
  for entry in snapshot {
    if entry.active && !self.closed {
      (entry.callback)(notification)
    }
  }
}

///|
fn BrowserBroadcastNotifier::publish(
  self : BrowserBroadcastNotifier,
  notification : @browser_core.QueueNotification,
) -> Unit {
  if self.closed {
    return
  }
  match self.channel {
    Some(ch) => js_post_broadcast(ch, notification.encode_json())
    None => ()
  }
}

///|
fn BrowserBroadcastNotifier::subscribe(
  self : BrowserBroadcastNotifier,
  callback : (@browser_core.QueueNotification) -> Unit,
) -> () -> Unit {
  if self.closed {
    return () => ()
  }
  let id = self.next_sub_id
  self.next_sub_id += 1
  let entry : SubscriberEntry = { id, active: true, callback, }
  self.subscribers.push(entry)
  () => {
    entry.active = false
    let mut idx = -1
    for i = 0; i < self.subscribers.length(); i = i + 1 {
      if self.subscribers[i].id == id {
        idx = i
        break
      }
    }
    if idx >= 0 {
      ignore(self.subscribers.remove(idx))
    }
  }
}

///|
fn BrowserBroadcastNotifier::close(self : BrowserBroadcastNotifier) -> Unit {
  if self.closed {
    return
  }
  self.closed = true
  for entry in self.subscribers {
    entry.active = false
  }
  self.subscribers.clear()
  match self.channel {
    Some(ch) => {
      js_close_broadcast(ch)
      self.channel = None
    }
    None => ()
  }
}
