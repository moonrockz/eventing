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
  callback : (@core.CommitNotification) -> Unit
}

///|
priv struct BroadcastNotifier {
  database : @core.IndexedDbName
  mut channel : JsBroadcastChannel?
  mut closed : Bool
  mut next_sub_id : Int32
  subscribers : Array[SubscriberEntry]
}

///|
fn BroadcastNotifier::new(
  database : @core.IndexedDbName,
  channel_name : @core.BroadcastChannelName?,
) -> BroadcastNotifier {
  let notifier : BroadcastNotifier = {
    database,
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
        match @core.CommitNotification::parse_untrusted(raw) {
          Some(notif) if notif.database() == notifier.database =>
            notifier.deliver(notif)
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
fn BroadcastNotifier::is_available(self : BroadcastNotifier) -> Bool {
  !self.closed && self.channel is Some(_)
}

///|
fn BroadcastNotifier::deliver(
  self : BroadcastNotifier,
  notification : @core.CommitNotification,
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
fn BroadcastNotifier::publish(
  self : BroadcastNotifier,
  notification : @core.CommitNotification,
) -> Unit {
  if self.closed {
    return
  }
  self.deliver(notification)
  match self.channel {
    Some(ch) => js_post_broadcast(ch, notification.to_json_string())
    None => ()
  }
}

///|
fn BroadcastNotifier::subscribe(
  self : BroadcastNotifier,
  callback : (@core.CommitNotification) -> Unit,
) -> IdbSubscription {
  let id = self.next_sub_id
  self.next_sub_id += 1
  let entry : SubscriberEntry = { id, active: !self.closed, callback, }
  if !self.closed {
    self.subscribers.push(entry)
  }
  { notifier: self, id, }
}

///|
fn BroadcastNotifier::unsubscribe(self : BroadcastNotifier, id : Int32) -> Unit {
  let kept : Array[SubscriberEntry] = []
  for entry in self.subscribers {
    if entry.id == id {
      entry.active = false
    } else if entry.active {
      kept.push(entry)
    }
  }
  self.subscribers.clear()
  for entry in kept {
    self.subscribers.push(entry)
  }
}

///|
fn BroadcastNotifier::close(self : BroadcastNotifier) -> Unit {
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

///|
/// Handle for an active commit notification subscription on an `IndexedDbStore`.
pub struct IdbSubscription {
  priv notifier : BroadcastNotifier
  priv id : Int32
}

///|
/// Cancels this subscription idempotently so no further `CommitNotification` callbacks run.
pub fn IdbSubscription::unsubscribe(self : IdbSubscription) -> Unit {
  self.notifier.unsubscribe(self.id)
}
