# Third-party code of the audio effects

Built by `Makefile` into `build/<platform>/libsgaudio.a`, which `tweak/Makefile` links. Only the files the
effects compile are here, each with its project's license beside it, unchanged except where said below.

| Directory | What for | Upstream | Commit | License |
|---|---|---|---|---|
| `libbs2b/` | Crossfeed | github.com/alexmarsev/libbs2b: `src/bs2b.c`, `bs2b.h`, `bs2btypes.h`, `bs2bversion.h` | `5ca2d59888df047f1e4b028e3a2fd5be8b5a7277` | MIT (`COPYING`) |
| `geode/` | Reverb, header-only: `SGDSPReverb.mm` includes it, so it is not in `libsgaudio.a` | github.com/epsilon-records/geode: `plugins/Geode/GeodeEngine.hpp`, `Fft.hpp` | `4be44e8884df19d6073fb41b97b63c5b65ef60f2` | MIT (`LICENSE`) |
| `sndfilter/` | Parked, not built: the reverb before Geode (`SGDSPReverbSndfilter.m`) | github.com/velipso/sndfilter: `src/reverb.c`, `reverb.h`, `snd.h` | `1e45029cc5eae2ad12dc7ca1e06c59693482ff90` | 0BSD (`LICENSE`) |
| `wdl/` | Liveprog (EEL2, portable bytecode, no JIT) | github.com/justinfrankel/WDL: `WDL/eel2/nseel-compiler.c`, `nseel-eval.c`, `nseel-ram.c`, `ns-eel.h`, `ns-eel-int.h`, `ns-eel-addfuncs.h`, `glue_port.h`; `WDL/wdltypes.h`, `wdlcstring.h`, `utf8_extended.h`, `denormal.h` | `8f4d783de745126ac8c201455dc30818c8613324` | zlib (`LICENSE`) |

`eel2-parser/` is spoti.pw's own code, not third party: EEL2's parser written by hand from `eel2.y`'s grammar,
and `rand()`. Upstream's `y.tab.c`/`y.tab.h` are Bison output (GPL with Bison's exception) and its
`nseel-cfunc.c` carries a Mersenne Twister, so neither is here.

`sndfilter/` is parked: kept, not built. It has two local changes, each marked `spoti.pw` in the source: a cascade of up to six biquads on
what goes round the tank on every pass (the Decay Rate EQ, `sf_reverb_setloopeq`), and `sf_reverb_retune`,
which takes `sf_advancereverb`'s parameters without clearing the tank, so turning a knob does not cut the tail.
