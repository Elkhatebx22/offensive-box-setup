-- Hyprland Lua Configuration (Modular)

local home = os.getenv("HOME")

-- 1. Variables (Must be loaded first)
dofile(home .. "/.config/hypr/vars.lua")

-- 2. Environment & Monitors
dofile(home .. "/.config/hypr/envs.lua")
dofile(home .. "/.config/hypr/monitors.lua")

-- 3. Autostart
dofile(home .. "/.config/hypr/autostart.lua")

-- 4. Look, Feel & Behavior (Must be loaded after colors)
dofile(home .. "/.config/hypr/look.lua")
dofile(home .. "/.config/hypr/input.lua")
dofile(home .. "/.config/hypr/keybindings.lua")
dofile(home .. "/.config/hypr/windows.lua")


-- DMS Include Configs (DMS owns colors, layout, blur, radius, outputs, cursor, input)
require("dms.colors")
require("dms.layout")
require("dms.binds")
require("dms.binds-user")
require("dms.outputs")
require("dms.windowrules")
require("dms.cursor")

-- Final overrides
hl.config({
    general = {
        gaps_in = 0,
        gaps_out = 0,
        border_size = 0,
        resize_on_border = false,
        ["col.inactive_border"] = "rgba(00000000)",
    },
    -- App windows only; DMS surfaces keep their own radius from Theme.windowRadius.
    decoration = {
        rounding = 0,
    },
    render = {
        cm_auto_hdr = 0,
    },
})
require("dms.input")
require("dms.animations")
