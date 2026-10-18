home_dir := if env_var_or_default('HOME', '') != '' { env_var('HOME') } else { env_var('USERPROFILE') }

# Build carl
build:
    npm run build

# Format the code
format:
    npx prettier --write "src/**/*.ts"
    stylua lua tests

# Lint the code (type-check + formatting check, no extra dependencies)
lint:
    npx tsc --noEmit
    npx prettier --check "src/**/*.ts"
    stylua --check lua tests
    selene lua tests

# Run tests
test:
    npm test
    nvim --headless -u NONE -l tests/run.lua

# Run carl with arguments
run *args:
    npm start -- {{args}}

# Compare models on the graded fixture tasks. See bench/README.md.
# Writes to bench/results/ and to its own carl home; the production event log is
# untouched. `just bench --help` lists the options.
bench *args: build
    node dist/bench.mjs {{args}}

# Build and install carl CLI to ~/.local/bin
install: build
    @echo '#!/usr/bin/env bash' > {{home_dir}}/.local/bin/carl
    @echo 'exec node "'`pwd`'/dist/carl.mjs" "$@"' >> {{home_dir}}/.local/bin/carl
    @chmod +x {{home_dir}}/.local/bin/carl

# Run the Lua specs for the nvim plugin
test-lua:
    nvim --headless -u NONE -l tests/run.lua
