# Building blocks

The owner's own libraries come first under "Don't reinvent the wheel" (House rules). Use one before
you write a graph, a container or an operator chain by hand, and before you add a third-party package
that does the same job. To add one, put a row in `PACKAGES` (`scripts/modules.py`) under its identity,
which is the repository's name in lowercase (`swiftprng`). Then list a product among a module's
dependencies as `"<identity>/<Product>"` (`"swiftprng/Generators"`), spelled as the session's list
spells them.

## How they are found

Nobody lists them. `.claude/settings.json` runs `scripts/building_blocks.py --hook` when a Claude
Code session starts, and its output, one line per library with its README's opening, status and
products, joins the session's context. A library is a repository of the owner's, neither a fork
nor archived, whose Package.swift names its package after the repository and offers `.library`
products, that has a release tag, and whose template stamp says `library` or that has no stamp. A
new library is in every session once its repository has a release; an app, a server or a game
never is. The answer is cached for six hours (`~/.cache/building-blocks`). The hook needs `gh`,
signed in; without it, or offline, it gives the last cached list, or nothing. Run
`python3 scripts/building_blocks.py` to see the list fresh.

A library whose line reads badly needs its README fixed: the line takes the first sentence of the
first paragraph of prose, past headings, badges, quotes, lists and code.

## Status

A 1.x library takes minor releases without API breaks, so its `PACKAGES` row is a bare version. A
0.x library may break its API in any minor release, and `check()` refuses a bare 0.x version. Here
the owner's libraries are never capped: a 0.x one's row is `range:<version>..<1.0.0`, which is what
`from:` means, and a release that breaks the API is fixed here when it lands. A third-party 0.x
package's row is `minor:<version>`. Most of the owner's libraries are 0.x and still growing: read
the library's backlog before you hand-write something it plans. A private repository is out of
reach for a public project, because SwiftPM resolves dependencies without the owner's credentials.
Only a private project can depend on one. Work in progress means the README asks not to depend on it yet.

## Notes

- SwiftPRNG: every seeded test, and any program whose randomness must replay, draws from it. Never
  hand-write a generator. `Xoroshiro128Plus(seed:)` gives the same numbers as a hand-written
  `SeededRandomNumberGenerator` (xoroshiro128+ seeded by SplitMix64), so replacing one changes no
  pinned value.
- DependencyInjection: any seam a test needs to replace (clocks, network, storage). Tests wrap
  their body in `withTestContainer { }` and register doubles there. Traffluent's library modules
  never depend on it (AGENTS.md, Seams and composition); `Examples/` and tests may.
- LinkerSets: `@Event` uses it through `EventMacro`, a `LinkerSetMacro`, and the library's own
  hand-written events through `@_DiscoverableEvent`, both of kind `"evnt"` and both writing
  EventMacros' own record macro, `#__eventRecord` (`recordMacroName`). A module that only reads
  records depends on `"linkersets/LinkerSetsRuntime"` (no macro, so no swift-syntax); a module that
  writes events' records depends on EventMacros alone, which re-exports the record type its
  expansion names; a macro plugin depends on `"linkersets/LinkerSetsMacroSupport"`.
  `"linkersets/LinkerSets"`, which builds LinkerSets' own `@LinkerSetEntry` plugin, is for test
  targets only.
- Afluent: a tracker's records go through its operators and `DeferredTask`. Products
  `"afluent/Afluent"` and, for test targets, `"afluent/AfluentTesting"`.
