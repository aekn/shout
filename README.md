# shout

Run shell commands in Neovim and jump to source locations in their output.
Inspired by [Emacs compilation mode].

`:Sh {command}` runs a command, `:Sh!` reruns it, `:Shh` stops it, and `:Sho`
opens the output. `:Shn` and `:Shp` move between source locations and `:Shg`
follows one.

There's a little more in `:help shout`.

[Emacs compilation mode]: https://www.gnu.org/software/emacs/manual/html_node/emacs/Compilation-Mode.html
