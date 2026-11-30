# TusdEscrow — self-contained end-to-end demo.
#
#   docker build -t tusdescrow .
#   docker run --rm tusdescrow
#
# The image starts a local anvil node (Shanghai hardfork) and runs the full
# bounty lifecycle — post -> claim -> submit -> release — against it,
# printing every step and the final balances. No network access, wallet, or
# hosted infrastructure is required.
FROM ghcr.io/foundry-rs/foundry:latest

WORKDIR /app
COPY . .
RUN forge build

ENTRYPOINT ["sh", "demo/run-e2e.sh"]
