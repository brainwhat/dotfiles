{
  description = "CLI tools for the remote development VPS";

  # `nixos-unstable` keeps developer tools reasonably current. The generated
  # flake.lock pins it to one exact revision until we deliberately update it.
  inputs.nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable";

  outputs = { nixpkgs, ... }:
    let
      # AlphaVPS4G reported x86_64 Linux during the read-only inventory.
      system = "x86_64-linux";
      pkgs = import nixpkgs { inherit system; };

      # claude-code and codex were removed from this list on 2026-09-11.
      # They release far faster than nixpkgs follows - at the moment of the
      # move nixpkgs carried claude-code 2.1.228 and codex 0.147.0 against
      # upstream 2.1.268 and 0.154.0 - and a Nix profile cannot self-update
      # at all, because the store is read-only and `claude update` /
      # `codex update` need to rewrite their own binary. Both now live in
      # ~/.local and update themselves:
      #   claude   native build on the `latest` channel, updates on launch
      #   codex    npm -g with prefix ~/.local, updated by `codex update`
      # Do not add either back here. The nix profile comes before
      # ~/.local/bin in the PATH that `bash -l` builds, so a reinstated
      # package silently shadows the self-updating copy.
      # `nodejs` stays - the codex npm install runs on it.
      cliTools = pkgs.buildEnv {
        name = "cli-tools";

        paths = with pkgs; [
          bat
          eza
          fd
          fzf
          gh
          gcc
          gnumake
          jq
          neovim
          nodejs
          ov
          python3
          ripgrep
          unzip
          zoxide
        ];

        # Link executables and shared support data into one compact profile.
        pathsToLink = [
          "/bin"
          "/share"
        ];
      };
    in
    {
      packages.${system} = {
        cli-tools = cliTools;
        default = cliTools;
      };
    };
}
