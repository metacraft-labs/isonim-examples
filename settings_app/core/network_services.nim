## settings_app/core/network_services.nim — the settings services behind a
## simulated connection.
##
## One wrapper for the whole interface: every operation goes through the
## same `NetworkSimulator`, so a profile applies uniformly to whichever
## implementation is wrapped (the stand-in in the editor, the real service
## in a test) and no implementation carries delays of its own.

import isonim/services/network
import services/demo_network

import ./services

export network, demo_network, services

proc withNetwork*(s: SettingsServices; sim: NetworkSimulator):
    SettingsServices =
  SettingsServices(
    loadSettings: proc(): PlatformFuture[SettingsValues] =
      sim.simulate[:SettingsValues]("loadSettings",
        proc(): PlatformFuture[SettingsValues] = s.loadSettings(),
        proc(v: SettingsValues): int = v.wireSize),
    saveSetting: proc(id: string; value: JsonNode): PlatformFuture[JsonNode] =
      sim.simulate[:JsonNode]("saveSetting",
        proc(): PlatformFuture[JsonNode] = s.saveSetting(id, value),
        proc(v: JsonNode): int = v.wireSize))

proc withNetwork*(s: SettingsServices; profile: NetworkProfile;
                  seed: int64 = 1): SettingsServices =
  s.withNetwork(newNetworkSimulator(profile, seed))
