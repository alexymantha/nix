{
  config,
  lib,
  pkgs,
  ...
}: let
  # Git uses a dedicated passphrase-protected key instead of the YubiKey agent,
  # which stays the default SSH_AUTH_SOCK for everything else.
  gitKey = "${config.home.homeDirectory}/.ssh/id_ed25519_git";

  # macOS: Apple's ssh reads the passphrase from the login Keychain (UseKeychain),
  # so no agent is needed. Nix's openssh does not support UseKeychain.
  # Linux: a separate ssh-agent caches the key; ksshaskpass stores the
  # passphrase in KWallet, which is unlocked at login.
  gitSshCommand =
    if pkgs.stdenv.isDarwin
    then "/usr/bin/ssh -i ${gitKey} -o IdentitiesOnly=yes -o IdentityAgent=none -o UseKeychain=yes"
    else "SSH_ASKPASS=${pkgs.kdePackages.ksshaskpass}/bin/ksshaskpass SSH_ASKPASS_REQUIRE=prefer ssh -i ${gitKey} -o IdentitiesOnly=yes -o IdentityAgent=$XDG_RUNTIME_DIR/ssh-agent-git.sock -o AddKeysToAgent=yes";

  # Commit signing goes through an agent so the passphrase is never typed.
  # macOS: Apple's launchd ssh-agent (SSH_AUTH_SOCK in the shell points at the
  # YubiKey agent instead) loads the key with the passphrase from the Keychain.
  # Linux: the same git agent as above, with ksshaskpass/KWallet.
  gitSigningProgram = pkgs.writeShellScript "git-ssh-sign" (
    if pkgs.stdenv.isDarwin
    then ''
      SSH_AUTH_SOCK="$(/bin/launchctl getenv SSH_AUTH_SOCK)"
      export SSH_AUTH_SOCK
      /usr/bin/ssh-add -q --apple-use-keychain ${gitKey} </dev/null >&2
      exec /usr/bin/ssh-keygen "$@"
    ''
    else ''
      export SSH_AUTH_SOCK="$XDG_RUNTIME_DIR/ssh-agent-git.sock"
      if ! ${pkgs.openssh}/bin/ssh-add -T ${gitKey}.pub 2>/dev/null; then
        SSH_ASKPASS=${pkgs.kdePackages.ksshaskpass}/bin/ksshaskpass SSH_ASKPASS_REQUIRE=force \
          ${pkgs.openssh}/bin/ssh-add -q ${gitKey} </dev/null >&2
      fi
      exec ${pkgs.openssh}/bin/ssh-keygen "$@"
    ''
  );

  # Standalone libsecret credential helper, extracted from a git build with
  # withLibsecret enabled. Only this single binary is installed (not the
  # whole git derivation) so it doesn't collide with programs.git's own git
  # package. Scoped to specific hosts below, not used as the default helper.
  gitCredentialLibsecret = pkgs.runCommand "git-credential-libsecret" {} ''
    mkdir -p $out/bin
    cp ${pkgs.git.override {withLibsecret = true;}}/libexec/git-core/git-credential-libsecret $out/bin/
  '';
in {
  programs.delta.enable = true; # Prettier diff viewer
  programs.delta.enableGitIntegration = true;

  programs.git = {
    enable = true;
    settings = {
      user = {
        name = "Alexy Mantha";
        email = "alexy@mantha.dev";
        signingkey = "${gitKey}.pub";
      };
      commit = {
        gpgsign = true;
        template = "${config.home.homeDirectory}/.gitmessage";
      };
      tag.gpgsign = true;
      core.sshCommand = gitSshCommand;
      gpg = {
        format = "ssh";
        ssh.program = "${gitSigningProgram}";
      };
      push = {
        autoSetupRemote = true;
      };
      # Only use the libsecret credential helper for this Gitea host; every
      # other remote keeps its own default (none, in this case).
      credential."https://gitea.homelab.mantha.org" = {
        helper = "libsecret";
      };
    };
  };

  home.file.".gitmessage".text = ''


    Signed-off-by: Alexy Mantha <alexy@mantha.dev>
  '';

  home.packages = [
    gitCredentialLibsecret
  ];

  systemd.user.services.ssh-agent-git = lib.mkIf pkgs.stdenv.isLinux {
    Unit.Description = "ssh-agent for the git SSH key";
    Service.ExecStart = "${pkgs.openssh}/bin/ssh-agent -D -a %t/ssh-agent-git.sock";
    Install.WantedBy = ["default.target"];
  };
}
