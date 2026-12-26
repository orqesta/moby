#!/bin/bash

while true; do
	if ! go run -mod=readonly ./cmd/engine-build -compiler go -mode static -out /usr/local/bin; then
		# If the build fails, sleep for 5 seconds and continue
		sleep 5
		continue
	fi
	dockerd --debug || true
	sleep 0.1
done
