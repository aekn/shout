NVIM_BIN ?= nvim
NVIM = $(NVIM_BIN) --headless -u NONE -i NONE

.PHONY: test bench

test:
	$(NVIM) -l tests/syntax.lua
	$(NVIM) -l tests/stream.lua
	$(NVIM) -l tests/core.lua
	$(NVIM) -l tests/navigation.lua
	$(NVIM) -l tests/output.lua
	$(NVIM) -l tests/lifecycle.lua
	$(NVIM) -l tests/integration.lua

bench:
	$(NVIM) -l tests/benchmark.lua
