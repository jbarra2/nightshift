The demo video: `nightshift-demo.mp4` (98 seconds, with captions), and the script that makes it.

`node demo/make.mts` renders `video.html` frame by frame in a headless browser and encodes it with ffmpeg in Docker, then checks the length, size and picture with `ffprobe`. `--stills` writes a few frames to look at instead. The images in `assets/` are cropped from real screenshots. The alerts are real, and the agent's incidents are the made-up ones in `evals/scenarios/`.
