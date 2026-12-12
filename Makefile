NVIM_BIN ?= nvim

.PHONY: test bench

test:
	$(NVIM_BIN) --headless -u NONE -i NONE -l tests/syntax.lua
	$(NVIM_BIN) --headless -u NONE -i NONE -l tests/stream.lua
	$(NVIM_BIN) --headless -u NONE -i NONE -l tests/core.lua
	$(NVIM_BIN) --headless -u NONE -i NONE -l tests/navigation.lua
	$(NVIM_BIN) --headless -u NONE -i NONE -l tests/output.lua
	$(NVIM_BIN) --headless -u NONE -i NONE -l tests/lifecycle.lua
	$(NVIM_BIN) --headless -u NONE -i NONE -l tests/integration.lua

bench:
	$(NVIM_BIN) --headless -u NONE -i NONE -l tests/benchmark.lua
