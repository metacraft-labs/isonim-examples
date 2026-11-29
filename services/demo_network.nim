## services/demo_network.nim — the connection the demo apps assume by
## default.
##
## Each app wraps its services in its own `withNetwork`
## (`<app>/core/network_services.nim`); this is the profile they share when
## no editor state or test names another one.

import isonim/services/network

export network

const
  DemoNetwork* = NetworkProfile(name: "demo", label: "Demo",
    latencyMs: 30, jitterMs: 20)
    ## Every answer arrives 30 to 50 ms after the request.
