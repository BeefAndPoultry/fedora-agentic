# can we set up zswap here? generate api key? install nvidia drivers?

%post --log=/var/log/agentic-post.log

# Delete window rules for installer
rm /etc/skel/.config/kwinrulesrc

# TODO: script to install nvidia drivers, then install llamora-deps, then wait for driver compile to finish, then run upgrade llamora-core

dnf upgrade -y --refresh || true

%end
