## editor_chrome/web/leaves.nim — Layer-1 web leaves for the
## chrome-icons showcase, over the headless ``MockRenderer``.
##
## The leaves themselves are written once, in ``leaves_body.nim``, which
## this module includes over ``MockRenderer``; ``dom_leaves.nim`` includes
## the same body over the browser DOM for the IsoNim Editor's live
## preview.

import isonim/core/computation  # createRenderEffect (the DSL wraps dynamic attrs in it)
import isonim/dsl/ui
import isonim/testing/mock_dom

import editor_chrome/core/types
import editor_chrome/core/views

type
  LeafRenderer = MockRenderer
  LeafNode = MockNode

include editor_chrome/web/leaves_body
