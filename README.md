# shout

A shell command runner for Neovim, inspired by [Emacs compilation mode].

Run shell commands asynchronously and navigate source locations from their
output.

## Commands

| Command | Description |
|---------|-------------|
| `:Sh {command}` | Run a shell command. |
| `:Shh` | Stop the running command. |
| `:Sho` | Open the output buffer. |
| `:Shn` | Jump to the next source location. |
| `:Shp` | Jump to the previous source location. |
| `:Shg` | Open the source location under the cursor. |

## Dials

Dials are named shell command abbreviations.

```lua
local shout = require("shout")

shout.dial("test", "make test")
shout.dial("cc", "clang -std=c23 -Wall -Wextra -pedantic")
```

Use them with `:Sh`:

```vim
:Sh @test
:Sh @cc main.c -o main
```

See `:help shout` for more details.

[Emacs compilation mode]: https://www.gnu.org/software/emacs/manual/html_node/emacs/Compilation.html
