# The test VM's NixOS config plus t3-sandbox's module, as a user would add it.
{
  imports = [
    /etc/nixos/configuration.nix
    /root/t3-sandbox/nix/module.nix
  ];
  users.users.link-probe.isNormalUser = true;
  t3-sandbox = {
    enable = true;
    user = "root";
    poolSize = "12GiB";
  };
}
