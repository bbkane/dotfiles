-- Native LSP, using the Neovim 0.11+/0.12 APIs (vim.lsp.config / vim.lsp.enable).
-- The nvim-lspconfig plugin ships the base lsp/<name>.lua data files (cmd,
-- filetypes, root_markers); we just enable the servers we want and turn on
-- native completion. Per-server overrides live in their own lsp/<name>.lua:
--   - lsp/gopls.lua  (gopls settings)
--   - lua_ls         needs no overrides; its settings (runtime, vim global,
--                    workspace library) come from .luarc.json in this directory.
--
-- The server binaries are NOT installed here - install them yourself (see
-- README.md "LSP Install"); this assumes they're on $PATH.

-- Python is split across two Astral servers (https://docs.astral.sh/):
--   ruff -> lint / format / code actions   ty -> type checking / hover / nav
-- bashls -> completion / hover; auto-discovers shellcheck (diagnostics) and
--           shfmt (formatting) on $PATH. Per-server shfmt opts in lsp/bashls.lua.
vim.lsp.enable({ "bashls", "gopls", "lua_ls", "ruff", "rust_analyzer", "ty" })

local augroup = vim.api.nvim_create_augroup("bbkane_lsp", { clear = true })

-- Native completion (built in since 0.11, no completion plugin needed).
-- On LSP attach omnifunc is auto-set, so <C-x><C-o> already works; this autocmd
-- upgrades that to autotrigger - the menu pops automatically as you type.
vim.api.nvim_create_autocmd("LspAttach", {
    group = augroup,
    callback = function(args)
        local client = vim.lsp.get_client_by_id(args.data.client_id)
        if not client then
            return
        end
        if client:supports_method("textDocument/completion") then
            vim.lsp.completion.enable(true, client.id, args.buf, { autotrigger = true })
        end
    end,
})

-- Request after insertion so the server sees the trigger character. Use each
-- server's advertised triggers (usually "(" and ","); <C-s> still works manually.
vim.api.nvim_create_autocmd({ "TextChangedI", "TextChangedP" }, {
    group = augroup,
    callback = function(args)
        if vim.api.nvim_get_mode().mode ~= "i" then
            return
        end
        local col = vim.api.nvim_win_get_cursor(0)[2]
        local char = vim.api.nvim_get_current_line():sub(col, col)
        for _, client in ipairs(vim.lsp.get_clients({
            bufnr = args.buf,
            method = "textDocument/signatureHelp",
        })) do
            local triggers = client.server_capabilities.signatureHelpProvider.triggerCharacters or {}
            if vim.tbl_contains(triggers, char) then
                -- Triggers also occur outside calls, where no signature is expected.
                vim.lsp.buf.signature_help({ focus = false, silent = true })
                return
            end
        end
    end,
})

-- Completion menu UX: show the menu (even for a single match) and highlight the
-- top match, but do NOT insert it into the buffer (noinsert) until accepted - so
-- typing a trigger like "." opens the list with the best match highlighted, and
-- the highlight follows as you keep typing to fuzzy-narrow. <Tab> accepts the
-- highlighted match, <C-e> dismisses.
vim.o.completeopt = "menu,menuone,noinsert,fuzzy"

-- <C-Space>: open LSP completion (falling back to <C-n> buffer-word completion
-- only if no LSP client returns results), or - if the menu is already open -
-- accept the highlighted match. Also mapped to <C-@> for terminals that send it.
local fallback_group = vim.api.nvim_create_augroup("bbkane_lsp_complete_fallback", { clear = true })

local function trigger_buffer_fallback(mode)
    -- Empty LSP completion leaves Neovim in `ic` ("eval") mode, where plain
    -- <C-n> stays in the empty list; <C-e> exits it before triggering <C-n>.
    local keys = mode == "ic" and "<C-e><C-n>" or "<C-n>"
    vim.api.nvim_feedkeys(vim.keycode(keys), "n", false)
end

local function trigger_lsp_with_buffer_fallback()
    local bufnr = vim.api.nvim_get_current_buf()
    vim.api.nvim_clear_autocmds({ group = fallback_group })
    local pos = vim.api.nvim_win_get_cursor(0)
    local tick = vim.b[bufnr].changedtick
    local pending = {}
    local saw_any = false

    vim.api.nvim_create_autocmd("LspRequest", {
        group = fallback_group,
        buf = bufnr,
        callback = function(ev)
            local req = ev.data.request
            if req.method ~= "textDocument/completion" then
                return
            end
            local key = ev.data.client_id .. ":" .. ev.data.request_id
            if req.type == "pending" then
                pending[key] = true
                saw_any = true
            elseif pending[key] then
                pending[key] = nil
                if not next(pending) then
                    vim.api.nvim_clear_autocmds({ group = fallback_group })
                    -- Schedule after vim.lsp.completion's own response handler runs.
                    vim.schedule(function()
                        local mode = vim.api.nvim_get_mode().mode
                        if vim.api.nvim_get_current_buf() ~= bufnr
                            or (mode ~= "i" and mode ~= "ic")
                            or vim.b[bufnr].changedtick ~= tick
                            or not vim.deep_equal(vim.api.nvim_win_get_cursor(0), pos)
                            or vim.fn.pumvisible() ~= 0
                        then
                            return
                        end
                        trigger_buffer_fallback(mode)
                    end)
                end
            end
        end,
    })

    vim.api.nvim_create_autocmd("InsertLeave", {
        group = fallback_group,
        buf = bufnr,
        once = true,
        callback = function()
            vim.api.nvim_clear_autocmds({ group = fallback_group })
        end,
    })

    vim.lsp.completion.get()
    if not saw_any then
        vim.api.nvim_clear_autocmds({ group = fallback_group })
        if vim.fn.pumvisible() == 0 then
            trigger_buffer_fallback(vim.api.nvim_get_mode().mode)
        end
    end
end

local function complete_or_accept()
    if vim.fn.pumvisible() ~= 0 then
        return vim.fn.complete_info({ "selected" }).selected == -1 and "<C-n><C-y>" or "<C-y>"
    end
    if #vim.lsp.get_clients({ bufnr = 0, method = "textDocument/completion" }) == 0 then
        return "<C-n>"
    end
    vim.schedule(trigger_lsp_with_buffer_fallback)
    return ""
end
vim.keymap.set("i", { "<C-Space>", "<C-@>" }, complete_or_accept, { expr = true, desc = "Open/accept completion" })

-- CodeLens (gopls' actionable hints, e.g. "run go mod tidy" on go.mod, generate,
-- govulncheck). Neovim 0.12's codelens is a self-refreshing capability (like
-- inlay hints), so enabling it globally is enough - supporting clients attach
-- automatically and it re-renders on buffer changes. Run the lens under the
-- cursor with <leader>cl. (gopls' "run test" lens is opt-in via lsp/gopls.lua.)
vim.lsp.codelens.enable(true)

-- Run the `source.organizeImports` code action synchronously for every attached
-- client that offers it (gopls and ruff both do). Source actions apply to the
-- whole file regardless of the range, so a cursor-position range is fine.
local function organize_imports(bufnr, timeout_ms)
    for _, client in ipairs(vim.lsp.get_clients({ bufnr = bufnr })) do
        if client:supports_method("textDocument/codeAction") then
            local params = vim.lsp.util.make_range_params(0, client.offset_encoding)
            params.context = { only = { "source.organizeImports" }, diagnostics = {} }
            local resp = client:request_sync("textDocument/codeAction", params, timeout_ms, bufnr)
            for _, action in pairs((resp or {}).result or {}) do
                local edit = action.edit
                -- Some servers defer the edit until codeAction/resolve.
                if not edit and action.data then
                    local resolved = client:request_sync("codeAction/resolve", action, timeout_ms, bufnr)
                    edit = resolved and resolved.result and resolved.result.edit
                end
                if edit then
                    vim.lsp.util.apply_workspace_edit(edit, client.offset_encoding)
                end
            end
        end
    end
end

-- On save: organize imports first, then format. Both run synchronously (no
-- async = true) so the write includes the result, and both are no-ops when no
-- attached server supports them. (Lua format style is set in .luarc.json.)
vim.api.nvim_create_autocmd("BufWritePre", {
    group = augroup,
    callback = function(args)
        organize_imports(args.buf, 2000)
        vim.lsp.buf.format({ bufnr = args.buf, timeout_ms = 2000 })
    end,
})

-- Neovim 0.11+ already provides default LSP keymaps on attach:
--   grn  rename            gra  code action        grr  references
--   gri  implementation    grt  type definition    gO   document symbols
--   K    hover             <C-s> signature help (insert mode)
--   [d / ]d  prev/next diagnostic    <C-w>d  show diagnostic float under cursor
-- go-to-definition isn't a default, so add it:
vim.keymap.set("n", "gd", vim.lsp.buf.definition, { desc = "LSP: go to definition" })

-- Extra <leader> maps (mini.clue shows these under <leader>):
--   <leader>cl  run the code lens under the cursor (e.g. gopls "run test")
-- (Diagnostic float for the line under the cursor is the built-in <C-w>d.)
-- (The diagnostics/symbol pickers - <leader>d, <leader>D, <leader>cs, <leader>co
--  - all live in lua/bbkane/pickers.lua.)
vim.keymap.set("n", "<leader>cl", vim.lsp.codelens.run, { desc = "LSP: run code lens" })

vim.diagnostic.config({
    -- virtual_text = true,
    virtual_lines = { overflow = "auto" },
    severity_sort = true,
})

-- :Diagnostics <mode> switches how diagnostics are shown (tab-completes):
--   virtual_lines  full messages on their own wrapped line(s) below the code
--   virtual_text   short message inline, to the right of the code
--   current_line   virtual_lines, but only for the line under the cursor
--   no_text        squiggles/underlines + signs only, no inline message
--   disabled       turn diagnostics off entirely
-- Underlines, signs, and severity_sort stay on for every display mode.
local diagnostic_modes = {
    virtual_lines = { virtual_lines = { overflow = "auto" }, virtual_text = false },
    virtual_text  = { virtual_lines = false, virtual_text = true },
    current_line  = { virtual_lines = { current_line = true, overflow = "auto" }, virtual_text = false },
    no_text       = { virtual_lines = false, virtual_text = false },
}
local function set_diagnostic_mode(mode)
    if mode == "disabled" then
        vim.diagnostic.enable(false)
        vim.notify("Diagnostics: disabled")
        return
    end
    local opts = diagnostic_modes[mode]
    if not opts then
        vim.notify("Unknown diagnostic mode: " .. mode, vim.log.levels.ERROR)
        return
    end
    vim.diagnostic.enable(true)
    vim.diagnostic.config(vim.tbl_extend("force", {
        severity_sort = true,
        underline = true,
        signs = true,
    }, opts))
    vim.notify("Diagnostics: " .. mode)
end
vim.api.nvim_create_user_command("Diagnostics", function(args)
    set_diagnostic_mode(args.args)
end, {
    nargs = 1,
    complete = function(arg_lead)
        local names = vim.tbl_keys(diagnostic_modes)
        table.insert(names, "disabled")
        table.sort(names)
        return vim.tbl_filter(function(m) return m:find(arg_lead, 1, true) == 1 end, names)
    end,
    desc = "Set diagnostic display mode",
})
