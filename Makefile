NVIM_BIN ?= nvim
NVIM = $(NVIM_BIN) --headless -u NONE -i NONE

.PHONY: test bench

test:
	$(NVIM) -l tests/shout.lua

bench:
	$(NVIM) -l tests/benchmark.lua
