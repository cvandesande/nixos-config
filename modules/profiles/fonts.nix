# Font rendering tuned toward Windows' ClearType look: RGB subpixel antialiasing
# plus TrueType bytecode hinting, which is what makes Segoe UI look so crisp
# there. nixpkgs FreeType already ships with the bytecode interpreter enabled,
# so it only needs to be switched on per-font here.
#
# Segoe UI itself is not in nixpkgs (the Microsoft font packages were removed
# over EULA concerns); pkgs/windows11-fonts vendors it from Microsoft's own
# evaluation ISO (unfree, allow-listed in profiles/unfree.nix). Inter stays
# aliased to sans-serif below as the free UI-font default.
#
# This file is the only rendering knob: Plasma 6's Fonts KCM reads and writes
# fontconfig files too (kcms/fonts/kxftconfig.cpp parses the global config and
# saves to ~/.config/fontconfig/fonts.conf), not kdeglobals as in KDE4, so the
# localConf below is what Plasma honours until a user overrides it there.

{ pkgs, ... }:

{
  fonts = {
    # dejavu, noto, liberation, ... (fonts.defaultFonts)
    enableDefaultPackages = true;

    packages = with pkgs; [
      inter     # closest free match to Segoe UI at UI sizes
      carlito   # metric-compatible with Calibri, for foreign documents
      cascadia-code   # the Windows Terminal font
      # the real Segoe UI, Calibri, Consolas et al. from Microsoft's eval ISO
      (callPackage ../../pkgs/windows11-fonts/package.nix {})
    ];

    fontconfig = {
      enable = true; # default on; stated for intent

      localConf = ''
        <?xml version="1.0"?>
        <!DOCTYPE fontconfig SYSTEM "fonts.dtd">
        <fontconfig>
          <match target="font">
            <edit name="antialias" mode="assign"><bool>true</bool></edit>
            <edit name="rgba" mode="assign"><const>rgb</const></edit>
            <edit name="lcdfilter" mode="assign"><const>lcddefault</const></edit>
            <edit name="hinting" mode="assign"><bool>true</bool></edit>
          <!-- bytecode hinting, not the autohinter: autohint off runs the
               font's own TrueType instructions and simply renders unhinted
               when a font has none, like Windows does. medium, not full, so
               cairo rasterises with FT_LOAD_TARGET_NORMAL (integer-pixel grid,
               like Windows GDI); full + rgba sends it TARGET_LCD, whose
               subpixel-grid snapping makes Segoe UI's spacing wobble -->
            <edit name="autohint" mode="assign"><bool>false</bool></edit>
            <edit name="hintstyle" mode="assign"><const>hintmedium</const></edit>
          </match>

          <alias binding="same">
            <family>sans-serif</family>
            <prefer><family>Inter</family></prefer>
          </alias>
        </fontconfig>
      '';
    };
  };
}
