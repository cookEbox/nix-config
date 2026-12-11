{ pkgs, unstable, ... }:

{
  imports = [
    ../configuration.nix
    ../gui.nix
    ../xmonad.nix
    ../mate.nix
    ../extra.nix
    ../gaming.nix
    ./hardware-configuration.nix
    ./keyd.nix
    ./chatgpt.nix
  ];

  nixpkgs.overlays = [
    (final: prev: {
      # Expose the Intel VA-API media driver only to Firefox.
      #
      # Do not add intel-media-driver to hardware.graphics.extraPackages:
      # doing that exposes iHD globally and currently crashes other
      # GPU-accelerated applications on this Arc B580.
      firefox = prev.symlinkJoin {
        name = "firefox-intel-vaapi-${prev.firefox.version}";

        paths = [
          prev.firefox
        ];

        nativeBuildInputs = [
          prev.makeWrapper
        ];

        postBuild = ''
          wrapProgram "$out/bin/firefox" \
            --set LIBVA_DRIVER_NAME "iHD" \
            --set LIBVA_DRIVERS_PATH "${prev.intel-media-driver}/lib/dri"
        '';

        meta = prev.firefox.meta;
      };
    })
  ];

  security.pam.loginLimits = [
    { domain = "*"; item = "nofile"; type = "soft"; value = "1048576"; }
    { domain = "*"; item = "nofile"; type = "hard"; value = "1048576"; }
  ];

  boot = {
    kernelModules = ["vfio-pci" "xe"];
    blacklistedKernelModules = ["nouveau"];
    kernelParams = ["amd_iommu=on"];
    loader = { 
      systemd-boot = {
        enable = true;
        configurationLimit = 10;
      };
    efi.canTouchEfiVariables = true;
    };
  };

  networking.hostName = "nixBox";

  hardware.graphics.enable32Bit = true; 

  environment.systemPackages = with pkgs; [
    virt-manager
    virt-viewer
    spice spice-gtk
    spice-protocol
    virtio-win
    win-spice
    virglrenderer
  ];

  services = { 
    logind.settings.Login = { IdleAction = "ignore"; };
    spice-vdagentd.enable = true;
    xserver = {
      videoDrivers = [ "modesetting" ];
      serverFlagsSection = ''
        Option "BlankTime" "0"
        Option "StandbyTime" "0"
        Option "SuspendTime" "0"
        Option "OffTime" "0"
      '';
    }; 
    tailscale.enable = true;
    flatpak = {
      enable = true;
      packages = [
        "org.kicad.KiCad"
        "io.github.tobagin.karere"
        {
          appId = "org.ladybird.Ladybird";
          origin = "ladybird";
          flatpakref = "https://flatpak.ladybird.org/ladybird.flatpakref";
          sha256 = "11yvglmzxaxzhlkiy2qvybvas2djl8rzzcad1j86dksb528csr3q";
        }
      ];
      update.auto = {
        enable = true;
        onCalendar = "weekly";
      };
    };
  };

  # virtualisation services
  virtualisation = {
    libvirtd = {
      enable = true;
      qemu = {
        swtpm.enable = true;

        # NixOS 25.11: the ovmf submodule was removed; OVMF images are available by default.
        # Keep this block minimal; if you need a specific OVMF variant later, we can re-add
        # the appropriate qemu/firmware configuration.
      };
    };
    spiceUSBRedirection.enable = true;
  };
}
