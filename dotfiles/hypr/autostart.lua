hl.on("hyprland.start", function()
    -- --all cannot be combined with explicit variable names; import the whole
    -- Hyprland session environment into both D-Bus activation and systemd --user.
    hl.exec_cmd("dbus-update-activation-environment --systemd --all")

    -- hl.exec_cmd("waybar")

    -- hl.exec_cmd("clipse -listen")
    -- hl.exec_cmd("wl-paste --type text --watch cliphist store")
    -- hl.exec_cmd("wl-paste --type image --watch cliphist store")
    -- hl.exec_cmd("SUPER", "V", hl.dsp.exec("cliphist list | wofi --dmenu | cliphist decode | wl-copy"))

    -- DMS owns polkit; hyprpolkitagent is disabled.
    -- hl.exec_cmd("udiskie --automount --notify --tray")
    -- hl.exec_cmd("swaybg -i /mnt/DATA/Media/Images/Wallpaper/best/6tfmqicz179h1.png -m fill")
    -- hl.exec_cmd("dms run")
--     hl.exec_cmd("nm-applet")
    -- hl.exec_cmd("hypridle")

    -- hl.exec_cmd("fcitx5 -d")

    -- Secret Service is provided by oo7 (Fedora 45) / DMS; legacy
    -- gnome-keyring-daemon autostart is not needed.
    -- hl.exec_cmd("hyprsunset --temperature 4500")

    -- DMS reads MPRIS players directly. Do not launch playerctld (or
    -- mpris-proxy) here: an MPRIS proxy registers as another player and DMS
    -- shows duplicate media cards for every active app.
end)
