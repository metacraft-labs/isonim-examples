## The task app's readiness measurement command reports, per state and
## profile, where the list ended and its readiness marks, ordered as the
## profiles are.

import std/[json, unittest]

import task_app/measure_readiness

suite "task measure_readiness":
  test "reports marks per state and profile, ordered by the profiles":
    let report = measureAll(@["Inbox", "Load fails (4G)"],
                            @["instant", "4g", "slow-3g"])
    let runs = report["runs"]
    check runs.len == 6
    let instant = runs[0]
    let fourG = runs[1]
    let slow = runs[2]
    check instant["state"].getStr == "Task App / Pages / Inbox"
    check instant["profile"].getStr == "instant"
    check fourG["profile"].getStr == "4g"
    check slow["profile"].getStr == "slow-3g"
    for run in [instant, fourG, slow]:
      check run["status"].getStr == "ready"
      for mark in ["tasks:first", "tasks"]:
        check run["marks"].hasKey(mark)
      # One answer: first content and completion at once.
      check run["marks"]["tasks:first"].getInt == run["marks"]["tasks"].getInt
    check instant["marks"]["tasks"].getInt == 0
    check instant["marks"]["tasks"].getInt < fourG["marks"]["tasks"].getInt
    check fourG["marks"]["tasks"].getInt < slow["marks"]["tasks"].getInt
    for i in 3 .. 5:
      let failed = runs[i]
      check failed["state"].getStr == "Task App / Pages / Load fails (4G)"
      check failed["status"].getStr == "failed"
      check failed["marks"].len == 0

  test "each state's own profile by default; unknown names are refused":
    let own = measureAll(@["Task App / Pages / Inbox (slow 3G)"], @[])
    check own["runs"].len == 1
    check own["runs"][0]["profile"].getStr == "slow-3g"
    check own["runs"][0]["marks"]["tasks"].getInt >= 2000
    expect ValueError:
      discard measureAll(@[], @["carrier-pigeon"])
    expect ValueError:
      discard measureAll(@["No such state"], @[])
