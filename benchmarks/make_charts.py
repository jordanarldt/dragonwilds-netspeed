"""Draws the README charts from saves.csv.   pip install matplotlib && python make_charts.py"""
import csv, os
import matplotlib
matplotlib.use("Agg")
import matplotlib.pyplot as plt
from matplotlib.lines import Line2D

HERE = os.path.dirname(os.path.abspath(__file__))
plt.rcParams.update({"font.family": ["Inter", "DejaVu Sans"], "font.size": 12})
THEMES = {"light": dict(bg="#ffffff", ink="#191919", sub="#666666", grid="#e6e6e6", before="#f47230", after="#257de0"),
          "dark": dict(bg="#191919", ink="#efefef", sub="#9c9c9c", grid="#383838", before="#e76624", after="#338ced")}


def load():
    saves = {}
    with open(os.path.join(HERE, "saves.csv")) as f:
        for r in csv.DictReader(f):
            s = saves.setdefault(r["save"], dict(limit=int(r["limit_bytes_per_s"]), t=[], kb=[]))
            s["t"].append(float(r["seconds_from_save"]))
            s["kb"].append(float(r["kb_sent"]))
    for s in saves.values():
        base = sorted(k for t, k in zip(s["t"], s["kb"]) if t < 0)[10]      # normal level before the save
        after = [(t, k) for t, k in zip(s["t"], s["kb"]) if t >= 0]
        big = [i for i, (t, k) in enumerate(after) if t < 1 and k > 3]      # the save's own data
        end = big[-1] + 1
        s["sent"] = sum(k for _, k in after[:end])
        s["back"] = next(after[i][0] for i in range(end, len(after) - 1) if min(k for _, k in after[i:i + 3]) >= 0.6 * base)
    return saves


def frame(c, w, h, title, sub):
    fig, ax = plt.subplots(figsize=(w, h), dpi=200, facecolor=c["bg"])
    ax.set_facecolor(c["bg"])
    fig.text(0.07, 0.94, title, color=c["ink"], size=15, weight="semibold", va="top")
    fig.text(0.07, 0.868, sub, color=c["sub"], size=11, va="top")
    for s in ax.spines.values():
        s.set_visible(False)
    ax.tick_params(colors=c["sub"], length=0, labelsize=11)
    ax.grid(axis="y", color=c["grid"], lw=0.8)
    ax.set_axisbelow(True)
    return fig, ax


def legend(ax, c, kind, **kw):
    st = dict(lw=2) if kind == "line" else dict(lw=0, marker="o", ms=8)
    h = [Line2D([], [], color=c["before"], **st), Line2D([], [], color=c["after"], **st)]
    ax.legend(h, ["Default limit (100,000 bytes/s)", "Raised limit (1,000,000 bytes/s)"], frameon=False,
              labelcolor=c["ink"], fontsize=11, **kw)


def timeline(saves, name, c):
    fig, ax = frame(c, 9, 4.9, "With the limit raised, updates resume right after the save",
                    "Data the server sends one player around an autosave, KB per second")
    fig.subplots_adjust(left=0.095, right=0.97, top=0.70, bottom=0.13)
    for key, col in (("default-2", c["before"]), ("mod-1", c["after"])):
        s = saves[key]
        for part in (lambda t: t < 0, lambda t: t >= 0):     # the last 0.5 s before the save wasn't logged
            pts = [(t + 0.05, k * 10) for t, k in zip(s["t"], s["kb"]) if part(t)]
            ax.plot(*zip(*pts), color=col, lw=2, solid_joinstyle="round", solid_capstyle="round")
    ax.axvline(0, color=c["sub"], lw=1)
    ax.set(xlim=(-2.5, 4), ylim=(0, 20), xticks=range(-2, 5))
    ax.set_yticks([0, 5, 10, 15, 20], ["0 KB/s", "5 KB/s", "10 KB/s", "15 KB/s", "20 KB/s"])
    ax.set_xlabel("Seconds from the start of the save", color=c["sub"], size=11)
    ax.text(0.42, 18.6, "Save data goes off the chart\n(over 1,300 KB per second)", color=c["sub"], size=10.5, va="top")
    ax.text(1.5, 2.1, "Default: almost nothing for 2.4 s", color=c["ink"], size=11, ha="center")
    legend(ax, c, "line", loc="lower left", bbox_to_anchor=(-0.038, 1.0), ncol=2, handlelength=1.4, borderpad=0.2)
    fig.savefig(os.path.join(HERE, "..", "images", f"timeline-{name}.png"), facecolor=c["bg"])
    plt.close(fig)


def recovery(saves, name, c):
    fig, ax = frame(c, 9, 4.9, "The wait grows with the size of the save, unless the limit is raised",
                    "Seconds until normal updates resume, by data sent. Each dot is one autosave")
    fig.subplots_adjust(left=0.07, right=0.97, top=0.70, bottom=0.13)
    x = [200, 370]
    ax.plot(x, [v * 1024 / 100000 for v in x], color=c["sub"], lw=1.5, ls=(0, (4, 2.7)))
    ax.text(300, 2.62, "Predicted at 100,000 bytes/s", color=c["sub"], size=11, ha="left")
    for s in saves.values():
        ax.plot(s["sent"], s["back"], "o", ms=10, color=c["before"] if s["limit"] == 100000 else c["after"],
                mec=c["bg"], mew=2, zorder=3)
    ax.set(xlim=(190, 375), ylim=(0, 4.4), yticks=range(5), xticks=range(200, 376, 50))
    ax.set_yticks(range(5), [f"{v} s" for v in range(5)])
    ax.set_xlabel("KB sent by the save", color=c["sub"], size=11)
    legend(ax, c, "dot", loc="lower left", bbox_to_anchor=(-0.01, 1.0), ncol=2, handletextpad=0.3, borderpad=0.2)
    fig.savefig(os.path.join(HERE, "..", "images", f"recovery-{name}.png"), facecolor=c["bg"])
    plt.close(fig)


if __name__ == "__main__":
    data = load()
    for k, s in data.items():
        print("%-10s limit %7d  sent %3.0f KB  back to normal %.1f s" % (k, s["limit"], s["sent"], s["back"]))
    for theme, colors in THEMES.items():
        timeline(data, theme, colors)
        recovery(data, theme, colors)
