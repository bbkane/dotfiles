-- https://wezfurlong.org/wezterm/troubleshooting.html#debug-overlay

-- Pull in the wezterm API
local wezterm = require("wezterm") ---@type Wezterm

local font = require("font")
local format_tab_title = require("format_tab_title")
-- ssh_domains.lua is symlinked from elsewhere and might not always be present
local has_ssh_domains, ssh_domains = pcall(require, "ssh_domains")

-- https://github.com/wez/wezterm/discussions/4728
local is_darwin <const> = wezterm.target_triple:find("darwin") ~= nil
local is_linux <const> = wezterm.target_triple:find("linux") ~= nil

-- This table will hold the configuration.
local config = {}

config = wezterm.config_builder() ---@type Config

-- needed by SSH and tmux
-- note that nvim needs TERM=wezterm, which I set in zsh aliases (see README.md)
config.term = 'xterm-256color'

-- This is where you actually apply your config choices

-- config.color_scheme = 'kanagawabones'
-- config.color_scheme = 'OneHalfBlack (Gogh)'
-- config.color_scheme = 'Scarlet Protocol'
-- config.color_scheme = "Solarized Dark Higher Contrast"
-- config.color_scheme = 'Modus-Vivendi'
-- config.color_scheme = 'MaterialDarker'
local appearance = wezterm.gui and wezterm.gui.get_appearance() or "Dark"
local prompt_theme = appearance:find("Dark") and "dark" or "light"
config.color_scheme = prompt_theme == "dark" and
    'Nucolors (terminal.sexy)' or 'Builtin Solarized Light'

-- Keep the initialized path across config reloads in this GUI process.
local theme_file = wezterm.GLOBAL.zsh_prompt_theme_file
if wezterm.gui and not theme_file then
    local cache_home = os.getenv("XDG_CACHE_HOME")
    if not cache_home or cache_home == "" then
        cache_home = wezterm.home_dir .. "/.cache"
    end
    local cache_dir = cache_home .. "/wezterm"
    local ok, _, err = wezterm.run_child_process({ "mkdir", "-p", "-m", "700", "--", cache_dir })
    if ok then
        theme_file = cache_dir .. "/prompt-theme"
        wezterm.GLOBAL.zsh_prompt_theme_file = theme_file
    else
        wezterm.log_error("Cannot create the zsh prompt theme cache directory: " .. err)
    end
end

wezterm.on("window-config-reloaded", function()
    if not theme_file then
        return
    end
    local contents = prompt_theme .. "\n"
    local current <close> = io.open(theme_file, "r")
    if current and current:read(#contents + 1) == contents then
        return
    end

    local file, err = io.open(theme_file, "w")
    if not file then
        wezterm.log_error("Cannot update the zsh prompt theme: " .. err)
        return
    end
    local written, write_err = file:write(contents)
    local closed, close_err = file:close()
    if not written or not closed then
        wezterm.log_error("Cannot update the zsh prompt theme: " .. (write_err or close_err))
    end
end)

if is_darwin then
    config.font_size = 18.0
    -- config.freetype_load_flags = 'NO_HINTING'
    -- config.freetype_render_target = "HorizontalLcd"
    -- config.freetype_load_target = "Light"
    config.cell_width = 0.9
    config.font = wezterm.font_with_fallback(font.font())
end

-- stop lagging on "Mission Contro" zoom out
-- https://github.com/wez/wezterm/issues/2669
config.window_decorations = "RESIZE|MACOS_FORCE_DISABLE_SHADOW|INTEGRATED_BUTTONS"

local window_frame_border_color <const> = "#484848"
config.window_frame = {
    -- https://wezfurlong.org/wezterm/config/appearance.html?h=tab#tab-bar-appearance-colors
    -- nil on non-darwin so it falls back to the default frame font size
    font_size = is_darwin and 15.0 or nil,
    -- Specify border thickness (e.g., '1px', '0.5cell')
    border_left_width = '1px',
    border_right_width = '1px',
    border_bottom_height = '1px',
    border_top_height = '1px',
    -- Specify border colors
    border_left_color = window_frame_border_color,
    border_right_color = window_frame_border_color,
    border_bottom_color = window_frame_border_color,
    border_top_color = window_frame_border_color,
}

config.enable_scroll_bar = true

config.mouse_bindings = {
    {
        event = { Down = { streak = 1, button = { WheelUp = 1 } } },
        mods = 'NONE',
        action = wezterm.action.ScrollByLine(-5)
    },
    {
        event = { Down = { streak = 1, button = { WheelDown = 1 } } },
        mods = 'NONE',
        action = wezterm.action.ScrollByLine(5)
    }
}

-- https://github.com/wez/wezterm/issues/253#issuecomment-672007120
config.keys = {
    -- Make Option-Left equivalent to Alt-b which many line editors interpret as backward-word
    { key = "LeftArrow",  mods = "OPT",        action = wezterm.action({ SendString = "\x1bb" }) },
    -- Make Option-Right equivalent to Alt-f; forward-word
    { key = "RightArrow", mods = "OPT",        action = wezterm.action({ SendString = "\x1bf" }) },

    { key = "LeftArrow",  mods = "CTRL|SHIFT", action = wezterm.action.MoveTabRelative(-1) },
    { key = "RightArrow", mods = "CTRL|SHIFT", action = wezterm.action.MoveTabRelative(1) },
}

if has_ssh_domains then
    config.unix_domains = ssh_domains.unix_domains()
end

-- https://wezfurlong.org/wezterm/config/lua/window-events/format-tab-title.html
wezterm.on("format-tab-title", format_tab_title.format_tab_title)

-- https://wezfurlong.org/wezterm/config/lua/window-events/open-uri.html?h=%27open+uri%27
local wezterm_browser = os.getenv("WEZTERM_BROWSER")
if wezterm_browser then
    wezterm.on("open-uri", function(window, pane, uri)
        wezterm.open_with(uri, wezterm_browser)
        return false
    end)
end

-- https://news.ycombinator.com/item?id=45753978
-- Hide the scrollbar when there is no scrollback or alternate screen is active
wezterm.on("update-status", function(window, pane)
    local workspace = wezterm.mux.get_active_workspace()
    if workspace and workspace ~= "" and workspace ~= "default" then
        window:set_right_status(workspace)
    end

    -- During workspace switches update-status can fire with a stale/missing
    -- pane (e.g. "pane id 0 not found in mux"), so bail out defensively.
    if pane == nil then
        return
    end

    local ok, dimensions = pcall(function()
        return pane:get_dimensions()
    end)
    if not ok or dimensions == nil then
        return
    end

    local overrides = window:get_config_overrides() or {}
    local desired = dimensions.scrollback_rows > dimensions.viewport_rows and
        not pane:is_alt_screen_active()

    -- set_config_overrides triggers a window reconfigure, and update-status
    -- fires frequently, so only write when the value actually changes.
    if overrides.enable_scroll_bar ~= desired then
        overrides.enable_scroll_bar = desired
        window:set_config_overrides(overrides)
    end
end)

-- and finally, return the configuration to wezterm
return config
