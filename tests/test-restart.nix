backend:
(import ./lib.nix) {
  inherit backend;
  name = "test-restart-${backend}";

  nodes.machine1 =
    { self, pkgs, ... }:
    let
      nginxImage = (import ./images.nix pkgs).nginx;
    in
    {
      imports = [ self.nixosModules.khepri ];

      virtualisation.diskSize = 8192;

      systemd.tmpfiles.rules = [ "d /srv/gate 0755 root root -" ];

      khepri = {
        ociBackend = backend;

        compositions.test.services = {
          # Exits until the test script creates /srv/gate/ready on the host, like a service whose
          # dependency outside the composition is not up yet.
          flaky = {
            image = nginxImage;
            restart = "unless-stopped";
            volumes = [ "/srv/gate:/gate:ro" ];
            cmd = [
              "sh"
              "-c"
              "test -f /gate/ready && exec nginx -g 'daemon off;'"
            ];
          };

          # Not restarted, so it keeps a start limit.
          oneshot = {
            image = nginxImage;
            restart = "no";
          };
        };
      };
    };

  testScript = ''
    def unit_property(unit, prop):
        return machine1.succeed(f"systemctl show -P {prop} khepri-service-test_{unit}.service").strip()

    machine1.wait_for_unit("multi-user.target")

    with subtest("a restarting unit has no start limit, a non-restarting one keeps it"):
        assert unit_property("flaky", "StartLimitIntervalUSec") == "0", unit_property("flaky", "StartLimitIntervalUSec")
        assert unit_property("oneshot", "StartLimitIntervalUSec") == "30s", unit_property("oneshot", "StartLimitIntervalUSec")

    with subtest("a crash-looping unit keeps retrying past the old start limit"):
        machine1.wait_until_succeeds(
            "test $(systemctl show -P NRestarts khepri-service-test_flaky.service) -ge 5", timeout=180
        )
        machine1.fail("systemctl is-failed --quiet khepri-service-test_flaky.service")

    with subtest("it comes up once its dependency is there"):
        machine1.succeed("touch /srv/gate/ready")
        machine1.wait_until_succeeds(
            f"{CLI} inspect --format '{{{{.State.Running}}}}' test_flaky | grep -q true", timeout=180
        )
        assert_active(machine1, "khepri-service-test_flaky.service")
  '';
}
