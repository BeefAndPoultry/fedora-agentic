# can we set up zswap here? generate api key? install nvidia drivers?

%post --log=/var/log/agentic-post.log

dnf upgrade -y --refresh || true

%end
