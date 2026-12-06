# shellcheck shell=bash
# Sourced by packaging/rpm/build-rpm.sh for FLAVOR=tak: stages the c4raven-tak package
# tree ("Raven on TAK Server", packaging/rpm/c4raven-tak.spec). Uses build-rpm.sh's
# HERE, REPO, OFFLINE_PAYLOAD, PKG_VERSION, SERVER_SHA and UI_SHA.
#
# Differences from the c4raven-server tree:
#   * no eud_handler* units, no raven-crl-reload (Raven runs no CoT
#     listeners and has no CA of its own in TAK mode)
#   * raven.service without eud_handler (as lib/tak.sh's
#     tak_raven_unit_filter does for script installs), plus the packaging/debian/
#     raven-tak-feed and raven-tak-helper units
#   * only the TAK-mode nginx sites; RAVEN_UI_PORT and RAVEN_SERVER_NAME are
#     filled in at install time
#   * lib/tak.sh and the raven-tak SELinux module

# The raven.service change, KEEP IN STEP with tak_raven_unit_filter in lib/tak.sh.
tak_raven_unit() {
  sed -e 's/^Requires=.*/Requires=cot_parser.service/' \
      -e '/^Requires=/a Wants=raven-tak-feed.service' "$1"
}

stage_tak() {
  local stage="$1" pkgdata units data_dir=/opt/raven/data f svc
  pkgdata="$stage/usr/share/c4raven-tak"
  units="$stage/usr/lib/systemd/system"

  for f in lib/installer.sh lib/poetry-requirements.txt lib/git_verified_blob.py lib/tak.sh nginx_configs/raven_tak_https nginx_configs/raven_tak_http \
           packaging/debian/raven-tak-feed.service packaging/debian/raven-tak-helper.service packaging/debian/raven-tak-helper.socket; do
    [ -f "$REPO/$f" ] || { echo "error: $f is missing from this checkout (needed for FLAVOR=tak)" >&2; exit 1; }
  done

  mkdir -p "$stage/etc/c4raven-tak" "$stage/usr/sbin" "$stage/usr/libexec/c4raven-tak" \
           "$stage/usr/libexec/raven-tak-helper" "$units" \
           "$pkgdata/nginx_configs" "$pkgdata/selinux" "$pkgdata/lib"

  # --- answer file, setup command, worker ---------------------------------
  install -m 600 "$HERE/setup-tak.conf"    "$stage/etc/c4raven-tak/setup.conf"
  install -m 755 "$HERE/c4raven-tak-setup" "$stage/usr/sbin/c4raven-tak-setup"
  install -m 755 "$HERE/configure-tak.sh"  "$stage/usr/libexec/c4raven-tak/configure-tak.sh"

  # --- systemd units --------------------------------------------------------
  tak_raven_unit "$REPO/packaging/debian/raven.service" > "$units/raven.service"
  for svc in cot_parser mediamtx raven-tak-feed; do
    install -m 644 "$REPO/packaging/debian/$svc.service" "$units/$svc.service"
  done
  install -m 644 "$REPO/packaging/debian/raven-tak-helper.service" "$units/raven-tak-helper.service"
  install -m 644 "$REPO/packaging/debian/raven-tak-helper.socket"  "$units/raven-tak-helper.socket"
  chmod 644 "$units"/*.service
  if grep -q 'eud_handler' "$units/raven.service"; then
    echo "error: the staged raven.service still requires eud_handler" >&2
    exit 1
  fi
  if [ -n "$OFFLINE_PAYLOAD" ]; then
    sed -i -e 's~/opt/raven/c4raven-server/\.venv/~/opt/raven/venv/~' \
           -e 's~^WorkingDirectory=/opt/raven/c4raven-server$~WorkingDirectory=/opt/raven/data~' \
           "$units"/*.service
    if grep -q 'c4raven-server' "$units"/*.service; then
      echo "error: a unit still points into the source checkout" >&2
      exit 1
    fi
  fi

  # --- data files ---------------------------------------------------------
  subst_tak() {
    sed -e "s~RAVEN_DATA_PLACEHOLDER~$data_dir~g" \
        -e "s~SERVER_CERT_FILE~$data_dir/tak/web.pem~g" \
        -e "s~SERVER_KEY_FILE~$data_dir/tak/web.key~g" \
        "$1" > "$2"
    chmod 644 "$2"
  }
  for f in raven_tak_https raven_tak_http mediamtx rabbitmq; do
    subst_tak "$REPO/nginx_configs/$f" "$pkgdata/nginx_configs/$f"
  done
  subst_tak "$REPO/mediamtx.yml" "$pkgdata/mediamtx.yml"
  install -m 644 "$REPO/lib/rabbitmq.conf" "$REPO/seed_admin.py" "$pkgdata/"
  install -m 644 "$HERE/proxy_params" "$pkgdata/proxy_params"
  install -m 755 "$HERE/nginx_default_server.py" "$pkgdata/nginx_default_server.py"
  install -m 644 "$HERE/raven-tak.cil" "$pkgdata/selinux/raven-tak.cil"
  if grep -rq 'RAVEN_DATA_PLACEHOLDER\|SERVER_CERT_FILE\|SERVER_KEY_FILE\|CA_CERT_FILE\|CA_CRL_FILE' "$pkgdata/"; then
    echo "error: unsubstituted placeholder left in staged data files" >&2
    exit 1
  fi
  # Filled in by configure-tak.sh: they must arrive intact.
  for f in RAVEN_UI_PORT RAVEN_SERVER_NAME; do
    grep -q "$f" "$pkgdata/nginx_configs/raven_tak_https" \
      || { echo "error: staged raven_tak_https lost its $f placeholder" >&2; exit 1; }
  done

  if [ -f "$REPO/lib/distro.sh" ]; then
    install -m 644 "$REPO/lib/distro.sh" "$pkgdata/lib/distro.sh"
  fi
  install -m 644 "$REPO/lib/installer.sh" "$pkgdata/lib/installer.sh"
  install -m 644 "$REPO/lib/poetry-requirements.txt" "$pkgdata/lib/poetry-requirements.txt"
  install -m 644 "$REPO/lib/git_verified_blob.py" "$pkgdata/lib/git_verified_blob.py"
  install -m 644 "$REPO/lib/tak.sh" "$pkgdata/lib/tak.sh"

  printf '%s' "$SERVER_SHA" > "$pkgdata/SERVER_SHA"
  printf '%s' "$UI_SHA"     > "$pkgdata/UI_SHA"
  chmod 644 "$pkgdata/SERVER_SHA" "$pkgdata/UI_SHA"
  if [ -n "$OFFLINE_PAYLOAD" ]; then
    cp -a "$OFFLINE_PAYLOAD" "$pkgdata/offline"
    printf '%s' "$PKG_VERSION" > "$pkgdata/offline/VERSION"
  fi
}
