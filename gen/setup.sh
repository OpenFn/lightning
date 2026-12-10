#!/bin/bash
set -e
apt-get update -qq && apt-get install -y -qq libsodium-dev build-essential unzip >/dev/null
if [ ! -x /opt/erlang/bin/erl ]; then
  mkdir -p /opt/erlang /opt/elixir
  curl -sfL https://builds.hex.pm/builds/otp/ubuntu-24.04/OTP-28.5.0.8.tar.gz | tar xz -C /opt/erlang --strip-components=1
  /opt/erlang/Install -minimal /opt/erlang >/dev/null
  curl -sfLo /tmp/elixir.zip https://builds.hex.pm/builds/elixir/v1.19.7-otp-28.zip
  unzip -qo /tmp/elixir.zip -d /opt/elixir && rm /tmp/elixir.zip
fi
ENVLINE='export PATH=/opt/elixir/bin:/opt/erlang/bin:$PATH LANG=C.UTF-8 LC_ALL=C.UTF-8'
echo "$ENVLINE" > /etc/profile.d/elixir.sh
grep -qF '/opt/elixir/bin' /root/.bashrc || echo "$ENVLINE" >> /root/.bashrc
export PATH=/opt/elixir/bin:/opt/erlang/bin:$PATH LANG=C.UTF-8 LC_ALL=C.UTF-8
mix local.hex --force >/dev/null && mix local.rebar --force >/dev/null
if [ -d lightning ]; then
  (cd lightning && mix deps.get >/dev/null && MIX_ENV=test mix compile >/dev/null \
    && MIX_ENV=test mix lightning.install_runtime >/dev/null) || echo "lightning precompile failed; builders will retry"
fi
