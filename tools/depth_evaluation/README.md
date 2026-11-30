# Host MiDaS inspection

Run from the repository root with Python, Pillow, NumPy, and `ai_edge_litert` installed:

```
python tools/depth_evaluation/evaluate.py tools/depth_evaluation/bus.jpg tools/depth_evaluation/demo01.jpg
```

`demo01.jpg` through `demo20.jpg` are examples from https://github.com/DepthAnything/Depth-Anything-V2/tree/main/assets/examples ; `bus.jpg` and `zidane.jpg` are from https://ultralytics.com/images/. They are illustrative material, not a labelled benchmark; rights remain with their owners. The script creates a 256-pixel central crop depth image next to each input, with higher inverse depth drawn brighter. Results from this machine are in `results.txt`. The comparison sheet displays the crop, not the full camera frame.

The bus photograph has visually identifiable foreground person, bus body, and background wall regions. Their raw median outputs were 719.72, 535.41, and 42.74 respectively. `demo01` shows broad road perspective; `demo06` shows bridge perspective; `demo10` shows an indoor room; `demo16` shows backlit people and bicycles. Inspection shows broad depth ordering but loss of thin geometry and object boundaries. `demo14` contains glass and shows uncertain blended structure. The examples also contain art, not only camera scenes. There are no controlled distance labels, systematic chair/table distance pairs, indoor corridor sequences, Android camera frames, or ground-truth alignment measurements. These results cannot validate collision detection or path safety.
