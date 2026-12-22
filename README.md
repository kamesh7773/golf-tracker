# Golf ball test tool

Finds the golf ball in your videos with two different methods and marks it, so
you can see which method works on your own shots. It also makes the finished
video, with the line of the shot drawn on it.

The iPhone app is in `ios` and uses the same code: see `ios/README.md`.

## How to use it

1. Put your videos in the `clips` folder.
2. Open Terminal and run:

       ~/Development/golf-tracker/track

3. Open `results/<your video>/tracer.mov`: the finished video.
   Solid line = the ball was seen. Dashed line = calculated. The line stops
   where the ball should land, and a ring marks the spot.
4. Open `results/<your video>/marked.mov` to check the tracking.
   Green = frame comparison. Pink = Apple's built-in detector.
   Yellow dashes = calculated, not seen: where the ball should be after it can
   no longer be seen. If the video stops before the ball lands, the last frame
   is held until it does.
   Grey = other movement that was not counted as the ball.
   The box in the top right is a close-up of the marked spot.

The numbers say where each method *thinks* the ball is. Only the marked video
tells you if it is right, so always check it.

## How to film

- Phone on a tripod, behind the ball, pointing where the shot will go.
- 60 frames per second or more, and a fast shutter (1/1000 s) if your camera app allows it.
- Leave about one second before the swing and three seconds after it.
- Record some shots against sky and some against trees.
- Slow motion works if the whole clip is slowed 2, 4 or 8 times and the ball is
  clearly seen. Normal speed is safer.

## If it marks the wrong thing

Look only at part of the picture (0 to 1, from the top left), or part of the time:

    ./track clips/shot.mov --region 0.3,0,0.4,1
    ./track clips/shot.mov --start 2 --end 5

`./track --help` lists everything, including how to make fake test videos.

## Limits

- It was tuned on computer-made videos and two real clips. Expect mistakes on new ones.
- The yellow part is a good guess, not a measurement. The top of the flight is
  usually close; the landing place can be clearly off, most of all when the ball
  was seen for under a second.
- To know where to stop the line, it looks for the far edge of the grass. If it
  cannot find it, it says so and assumes flat ground, and the line can then stop
  too early or too late.
- It expects a view from behind: a path counts as a ball only if it starts by
  going up the picture, slows down on screen and does not grow. Frame comparison
  also ignores paths under 0.25 s.
- The first one or two marks can be on the club instead of the ball.
- In a video with no ball it can still mark something by mistake.
- Apple's detector can give slightly different answers each time you run it.
