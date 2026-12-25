## The settings app's readiness measurement command reports, per state and
## profile, where the values ended and their readiness marks, ordered as
## the profiles are.

import std/[json, unittest]

import settings_app/measure_readiness

suite "settings measure_readiness":
  test "reports marks per state and profile, ordered by the profiles":
    let report = measureAll(@["Preferences", "Load fails (4G)"],
                            @["instant", "4g", "slow-3g"])
    let runs = report["runs"]
    check runs.len == 6
    let instant = runs[0]
    let fourG = runs[1]
    let slow = runs[2]
    check instant["state"].getStr == "Settings App / Pages / Preferences"
    check instant["profile"].getStr == "instant"
    check fourG["profile"].getStr == "4g"
    check slow["profile"].getStr == "slow-3g"
    for run in [instant, fourG, slow]:
      check run["status"].getStr == "ready"
      for mark in ["values:first", "values"]:
        check run["marks"].hasKey(mark)
      check run["marks"]["values:first"].getInt ==
        run["marks"]["values"].getInt
    check instant["marks"]["values"].getInt == 0
    check instant["marks"]["values"].getInt < fourG["marks"]["values"].getInt
    check fourG["marks"]["values"].getInt < slow["marks"]["values"].getInt
    for i in 3 .. 5:
      let failed = runs[i]
      check failed["state"].getStr == "Settings App / Pages / Load fails (4G)"
      check failed["status"].getStr == "failed"
      check failed["marks"].len == 0

  test "each state's own profile by default; unknown names are refused":
    let own = measureAll(@["Customised (slow 3G)"], @[])
    check own["runs"].len == 1
    check own["runs"][0]["profile"].getStr == "slow-3g"
    check own["runs"][0]["marks"]["values"].getInt >= 2000
    expect ValueError:
      discard measureAll(@[], @["carrier-pigeon"])
    expect ValueError:
      discard measureAll(@["No such state"], @[])
