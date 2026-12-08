backend:
(import ./lib.nix) {
  inherit backend;
  name = "test-hardening-${backend}";

  nodes.machine1 =
    { self, pkgs, ... }:
    let
      images = import ./images.nix pkgs;

      # nginx itself needs root and a writable root; the test only needs a running process.
      idleService = {
        image = images.nginx;
        cmd = [
          "sleep"
          "infinity"
        ];
        restart = "unless-stopped";
      };
    in
    {
      imports = [ self.nixosModules.khepri ];

      khepri = {
        ociBackend = backend;

        compositions.test.services = {
          hardened = idleService // {
            user = "1000:1000";
            readOnly = true;
            tmpfs = [ "/scratch:mode=1777" ];
            securityOpt = [ "no-new-privileges" ];
          };
          privileged = idleService // {
            privileged = true;
          };
        };
      };

      system.stateVersion = "26.05";
    };

  testScript =
    { ... }:
    ''
      start_all()
      for service in ["hardened", "privileged"]:
          machine1.wait_for_unit(f"khepri-service-test_{service}.service")
      assert_composition(machine1, "test", services=["hardened", "privileged"])

      def in_container(cmd, container="test_hardened"):
          return machine1.succeed(f"{CLI} exec {container} sh -c '{cmd}'").strip()

      # privileged: the container holds every capability the host's root holds.
      cap_eff = "grep ^CapEff /proc/self/status | cut -f2"
      host_caps = machine1.succeed(cap_eff).strip()
      privileged_caps = in_container(cap_eff, container="test_privileged")
      assert privileged_caps == host_caps, f"CapEff {privileged_caps}, host {host_caps}"

      # user
      assert in_container("id -u") == "1000"
      assert in_container("id -g") == "1000"
      # readOnly: the root is not writable, the tmpfs is.
      # Checked on the mount flags: as uid 1000, a failing write to / proves nothing.
      root_flags = in_container("grep \" / \" /proc/mounts | cut -d\" \" -f4").split(",")
      assert "ro" in root_flags, f"root mount flags: {root_flags}"
      in_container("touch /scratch/probe")
      assert "/scratch" in in_container("grep tmpfs /proc/mounts | cut -d\" \" -f2")
      # securityOpt
      assert in_container("grep ^NoNewPrivs /proc/self/status | cut -f2") == "1"
    '';
}
