{ pkgs, unstable, ... }:

{
  imports = [ 
               ./gtk
               ./emacs
	];

  home = { 
    packages = with pkgs; [ 
      (evolutionWithPlugins.override {
        plugins = [
          evolution
          evolution-ews
        ];
      })
      unstable.codex
      zathura
      nftables
      figlet
      toilet
      lutris
      ferium
      brave
      zoom-us
      discord
      teams-for-linux
      rclone
      android-file-transfer
      thunderbird
      onlyoffice-desktopeditors
      deja-dup
      redshift
      networkmanagerapplet
      simple-scan
      mate-tweak
      dconf2nix
      gnupg
      xclip
      hydra-check
      xdotool
      git-crypt
      nix-prefetch-git
      mpv
      cmus
      gccgo13
      go
      android-tools
      xclip
      gccgo13
      krita
      virtiofsd
      mediainfo
      audacity
      gimp
      weechat
      obs-studio
      direnv
      bash-language-server
      freecad
      keymapp
      mesa-demos
      unstable.proton-vpn
      xournalpp
      jdk17
      wineWow64Packages.staging 
      winetricks 
      claude-code
    ];
  };
}
