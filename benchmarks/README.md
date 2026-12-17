# Benchmark data

`saves.csv` holds the data sent to one player around seven autosaves, in 0.1 s steps. Only packet sizes and times were recorded, never their contents.

| Column | Meaning |
|---|---|
| `save` | Which autosave. `default-*`: default limit. `config-1`: raised limit, player edited their config. `mod-1`: raised limit, this mod |
| `limit_bytes_per_s` | The player's speed limit at the time |
| `seconds_from_save` | Time from the start of the save. The last 0.5 s before each save wasn't logged |
| `kb_sent` | KB sent in that 0.1 s, rounded to 0.1 |

"Updates resume" is the first moment after the save's data when traffic is back to at least 60% of its normal level and stays there for 0.3 s (or to the end of the recording).

To redraw the charts: `pip install matplotlib`, then `python make_charts.py`.
