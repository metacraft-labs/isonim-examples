## settings_app/android/view_root.nim — the reactive root of the settings
## View the Android host builds, rebuilt without leaking the previous one.
##
## The root is shared by every native host (`services/view_root`); this
## module keeps the settings Android entry's import path.

import services/view_root

export view_root
