NVIM ?= nvim

.PHONY: test

test:
	$(NVIM) --headless -u NONE -l tests/check_syntax.lua
	$(NVIM) --headless -u NONE -l tests/test_pure.lua
	$(NVIM) --headless -u NONE -l tests/test_output.lua
	$(NVIM) --headless -u NONE -l tests/test_session.lua
	$(NVIM) --headless -u NONE -l tests/test_process.lua
	$(NVIM) --headless -u NONE -l tests/test_nvim.lua
