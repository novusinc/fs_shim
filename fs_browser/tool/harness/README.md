# OPFS harness

Pages that compare two versions of the OPFS file system (`fileSystemOpfsWeb`) in real browsers: what it does, how it behaves
when writers and readers collide, how long it takes and how much memory it uses. They are run by hand, not by the tests or CI.
The runner drives the browsers of a Mac.

## Build

From any folder, with `DART` naming the `dart` to use (default: the one on the path):

```sh
fs_browser/tool/harness/build.sh <out folder> [dart compile flags]
```

Each `main_*.dart` becomes a page in `<out folder>/<name>`. `-DBIG_MIB=32` sets the size of the largest benchmark rows (256 by
default), `-DMEMORY_MIB=1024` that of the memory page (256). `-DONLY='part of a name;another'` and `-DROUNDS=15` measure
some benchmark rows again, with more rounds. To compare with another version, copy this folder into a checkout
of it and build there.

## Run

```sh
python3 fs_browser/tool/harness/run.py <chrome|firefox|safari> <out folder>/<name> <result file> [time limit in seconds]
```

| Page | What it prints |
| --- | --- |
| `probe` | `PROBE \| situation \| what happened`: compare two versions line by line |
| `race`, `hard`, `readrace`, `whole` | calls that failed, and wrong results, when writers and readers of one file collide |
| `tabs` | the same for two page contexts writing one file |
| `bench` | `BENCH \| operation \| median milliseconds` |
| `memory` | marks phases; in Chrome the runner reports the renderer's peak memory in each |

## What the runner keeps clean

Chrome and Firefox run headless on a throwaway profile, and the runner removes what they leave in the temporary folder. It
reports a copy of Chrome or a `FileSystemWritableStream*` file that appeared.

**Safari** is your own browser. WebKit keeps a copy on disk of every file written with `createWritable`, so the runner makes
that call fail there: run only versions that do not use it. Keep large rows small (`-DBIG_MIB=32`): files go into your Safari
profile. The page closes its own tab.
