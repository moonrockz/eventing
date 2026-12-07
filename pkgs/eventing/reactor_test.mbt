///|
priv enum AccountNoticeEvent {
  NoticeBalanceDropped(Int32)
  NoticeAccountClosed
}

///|
priv enum BusEvent {
  Account(AccountNoticeEvent)
  Heartbeat
}

///|
#derive(Eq, Debug)
priv enum FollowUpCmd {
  SendLowBalanceAlert(Int32)
  ScheduleReview(Int32)
  ArchiveAccount
}

///|
#derive(Eq, Debug)
priv enum OuterCmd {
  Dispatch(FollowUpCmd)
}

///|
fn low_balance_reactor() -> @eventing.Reactor[AccountNoticeEvent, FollowUpCmd] {
  @eventing.Reactor(react=event => {
    match event {
      NoticeBalanceDropped(balance) =>
        if balance < 100 {
          [SendLowBalanceAlert(balance), ScheduleReview(balance)]
        } else {
          []
        }
      NoticeAccountClosed => []
    }
  })
}

///|
fn archive_reactor() -> @eventing.Reactor[AccountNoticeEvent, FollowUpCmd] {
  @eventing.Reactor(react=event => {
    match event {
      NoticeAccountClosed => [ArchiveAccount]
      NoticeBalanceDropped(_) => []
    }
  })
}

///|
test "Reactor emits zero or more follow-up commands and empty emits none" {
  let reactor = low_balance_reactor()
  assert_eq(reactor.react(NoticeBalanceDropped(150)), [])
  assert_eq(reactor.react(NoticeBalanceDropped(25)), [
    SendLowBalanceAlert(25),
    ScheduleReview(25),
  ])
  assert_eq(reactor.react(NoticeAccountClosed), [])
  let empty : @eventing.Reactor[AccountNoticeEvent, FollowUpCmd] = @eventing.Reactor::empty()
  assert_eq(empty.react(NoticeBalanceDropped(10)), [])
  assert_eq(empty.react(NoticeAccountClosed), [])
}

///|
test "Reactor combine concatenates emitted commands in order and maps events and commands" {
  let first = low_balance_reactor()
  let second = @eventing.Reactor(react=event => {
    match event {
      NoticeBalanceDropped(balance) =>
        if balance < 50 {
          [ArchiveAccount]
        } else {
          []
        }
      NoticeAccountClosed => [ArchiveAccount]
    }
  })
  let combined = first.combine(second)
  assert_eq(combined.react(NoticeBalanceDropped(20)), [
    SendLowBalanceAlert(20),
    ScheduleReview(20),
    ArchiveAccount,
  ])
  assert_eq(combined.react(NoticeBalanceDropped(80)), [
    SendLowBalanceAlert(80),
    ScheduleReview(80),
  ])
  assert_eq(combined.react(NoticeAccountClosed), [ArchiveAccount])
  assert_eq(combined.react(NoticeBalanceDropped(200)), [])
  let adapted = first
    .combine(archive_reactor())
    .map_event(bus_event => {
      match bus_event {
        Account(e) => Some(e)
        Heartbeat => None
      }
    })
    .map_command(cmd => Dispatch(cmd))
  assert_eq(adapted.react(Heartbeat), [])
  assert_eq(adapted.react(Account(NoticeBalanceDropped(40))), [
    Dispatch(SendLowBalanceAlert(40)),
    Dispatch(ScheduleReview(40)),
  ])
  assert_eq(adapted.react(Account(NoticeAccountClosed)), [
    Dispatch(ArchiveAccount),
  ])
}
