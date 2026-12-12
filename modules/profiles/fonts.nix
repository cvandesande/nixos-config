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
          <!-- default: smooth subpixel text (like Windows' DirectWrite
               "natural" mode, how modern Windows browsers render web text);
               gridfitting uninstructed or web fonts makes spacing wobble
               under Firefox's subpixel positioning -->
          <match target="font">
            <edit name="antialias" mode="assign"><bool>true</bool></edit>
            <edit name="rgba" mode="assign"><const>rgb</const></edit>
            <edit name="lcdfilter" mode="assign"><const>lcddefault</const></edit>
            <edit name="hinting" mode="assign"><bool>true</bool></edit>
            <edit name="autohint" mode="assign"><bool>true</bool></edit>
            <edit name="hintstyle" mode="assign"><const>hintslight</const></edit>
          </match>

          <!-- exception: the desktop UI stack gets GDI-style gridfitting,
               which is what makes Segoe UI look crisp on Windows.
               one <test> per family: multi-value tests are unsupported
               at target="font" (fontconfig warns and ignores them) -->
          <match target="font">
            <test name="family"><string>Segoe UI</string></test>
            <edit name="autohint" mode="assign"><bool>false</bool></edit>
            <edit name="hintstyle" mode="assign"><const>hintmedium</const></edit>
          </match>
          <match target="font">
            <test name="family"><string>Segoe UI Variable Text</string></test>
            <edit name="autohint" mode="assign"><bool>false</bool></edit>
            <edit name="hintstyle" mode="assign"><const>hintmedium</const></edit>
          </match>
          <match target="font">
            <test name="family"><string>Segoe UI Variable Display</string></test>
            <edit name="autohint" mode="assign"><bool>false</bool></edit>
            <edit name="hintstyle" mode="assign"><const>hintmedium</const></edit>
          </match>
          <match target="font">
            <test name="family"><string>Segoe UI Variable Small</string></test>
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
