{
  combinators,
  lib,
  pkgs,
  ...
}:
let
  inherit (combinators)
    add-cleanup
    add-pkg-deps
    add-runtime
    compose
    include-once
    noescape
    ro-bind
    ;
in
{
  sig = "String -> String -> Combinator";
  doc = ''
    Allows programs in the jail to execute a script that runs outside of the
    jail.

    This works by exposing a shim script within the jail that uses a FIFO
    mounted in to request to spawn the provided script outside of the jail.
    Upon spawning, more FIFOs are created for stdin, stdout, stderr and exit
    status, which relay these from the program running on the host back to the
    shim in the jail.

    Example:
    ```nix
    run-on-host "get-host-file-size" ${"''"}
      # This runs *outside* of the jail
      if [ -f "$1" ]; then
        wc -c < "$1"
      else
        echo "$1 is not a file on the host"
      fi
    ${"''"}
    ```

    This exposes a program inside the jail called `get-host-file-size` that
    returns the size of the file passed in without needing to give the jail
    read access to any files.
  '';
  impl =
    shimName: script:
    let
      setUpRunOnHostLoop = pkgs.writeShellApplication {
        name = "set-up-run-on-host-loop";
        text = ''
          # This script sets up a new run-on-host loop. `tmp_dir` should be
          # mounted read-only into the jail.
          #
          # Usage: set-up-run-on-host-loop <tmp_dir> <bin_to_run>
          #
          # It creates a control FIFO at $tmp_dir/ctrl. The jail initiates a
          # new spawn by writing a NUL byte separated argv list to the control
          # FIFO, this script receives that, generates a new ID directory
          # within the tmp_dir, and hands the ID back to the jail via the
          # control FIFO.

          tmp_dir=$1
          bin_to_run=$2

          mkfifo "$tmp_dir/ctrl"
          id=0
          while true; do
            id=$((id + 1))
            mapfile -d "" -t argv < "$tmp_dir/ctrl"
            mkdir "$tmp_dir/$id"
            mkfifo "$tmp_dir/$id/"{stdin,stdout,stderr,exit}
            echo "$id" > "$tmp_dir/ctrl"
            (
              exit_code=0
              "$bin_to_run" \
                "''${argv[@]}" \
                < "$tmp_dir/$id/stdin" \
                > "$tmp_dir/$id/stdout" \
                2> "$tmp_dir/$id/stderr" \
                || exit_code=$?
              echo "$exit_code" > "$tmp_dir/$id/exit"
              rm -rf "''${tmp_dir:?}/$id"
            ) &
          done
        '';
      };

      sanitizedShimName = lib.strings.sanitizeDerivationName shimName;
      tmpDirInJailPath = "/run/run-on-host-${sanitizedShimName}";

      scriptToRunOnHost = pkgs.writeShellApplication {
        name = "${shimName}-on-host";
        text = script;
      };
    in
    compose [
      # register cleanup handlers
      (include-once "run-on-host" (compose [
        (add-runtime ''
          RUN_ON_HOST_LOOP_PIDS=()
          RUN_ON_HOST_TMP_DIRS=()
        '')
        (add-cleanup ''
          for P in "''${RUN_ON_HOST_LOOP_PIDS[@]}"; do
            kill "$P" || true
          done
          for T in "''${RUN_ON_HOST_TMP_DIRS[@]}"; do
            rm -rf "$T"
          done
        '')
      ]))
      (include-once "run-on-host-${sanitizedShimName}" (compose [
        # add host loop to spawn scripts on host
        (add-runtime ''
          # Set up shim "${sanitizedShimName}" to run on host
          RUN_ON_HOST_TMP=$(mktemp -d)
          ${pkgs.lib.getExe setUpRunOnHostLoop} "$RUN_ON_HOST_TMP" ${pkgs.lib.getExe scriptToRunOnHost} &
          RUN_ON_HOST_LOOP_PIDS+=($!)
          RUN_ON_HOST_TMP_DIRS+=("$RUN_ON_HOST_TMP")
          RUNTIME_ARGS+=(--ro-bind "$RUN_ON_HOST_TMP" ${tmpDirInJailPath})
        '')

        # add shim in the jail
        (add-pkg-deps [
          (pkgs.writeShellApplication {
            name = shimName;
            runtimeInputs = [ pkgs.util-linux ];
            text = ''
              id=$(flock ${tmpDirInJailPath}.lock ${
                pkgs.lib.getExe (
                  pkgs.writeShellApplication {
                    name = "${shimName}-locked";
                    text = ''
                      printf '%s\0' "$@" > ${tmpDirInJailPath}/ctrl
                      cat ${tmpDirInJailPath}/ctrl
                    '';
                  }
                )
              } "$@")
              d="${tmpDirInJailPath}/$id"
              cat <&0 >"$d/stdin"  & in_pid=$!
              cat <"$d/stdout"     & out_pid=$!
              cat <"$d/stderr" >&2 & err_pid=$!

              read -r exit_code <"$d/exit"
              kill "$in_pid" 2>/dev/null || true
              wait "$out_pid" "$err_pid" || true
              exit "$exit_code"
            '';
          })
        ])
      ]))
    ];
}
