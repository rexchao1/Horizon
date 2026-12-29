# Comfort: what tires eyes in the glasses, and what Horizon does about it

Read before changing sizes, brightness, colours or default layouts. **E** is evidence, **J** our own judgement. Almost no study used glasses
like these for a working day, so a wearer's word outweighs this page. 1 glasses pixel = 1.38 arc minutes (′).

| | What is known | So |
| --- | --- | --- |
| **Text size** | E: reading slows below an x-height of 0.2° = 12′, some people from 9′, others only from 18′ [1]. Text blurred below normal eyesight brings on eye strain and nausea fast [2]. | A 13 pt letter x is 12.3′ high at 1440 points a monitor, 10.5′ at 1680, **9.2′ at 1920**, 6.9′ at 2560. Default to **1440 points ("large")**, or at 1920 set text to 17 pt. Never below 9′. |
| **Stillness** | E: shaking is noticed from about 2′ (2.0′ in the dark, 2.5′ in a lit room), more the darker the room [3]. In VR, shaking too small to notice still caused discomfort over 90 minutes [4]. | Under 1.5 pixels, and lower is still worth it. Shimmering letters are counted too: the `crawl` of `horizon-probe text`. |
| **Delay** | E: against a true still reference people notice 3 ms on average [5]. | Prediction must hide the rest; `horizon-probe steadiness`. |
| **Dark or light** | E: on see-through glasses light text on dark gave less fatigue than dark on light (16.7 against 21.1 points, 19 people) and fewer reading errors [6]. | Recommend macOS dark mode. For pages that stay white: `Comfort.white`. |
| **Brightness** | E: an hour of reading on a bright screen lowers blinking, a sign of fatigue [7]. The 1S reaches 700 cd/m² by its data sheet, several times an office monitor. J: a white page should look like paper in the same room. | Lowest brightness on the glasses that reads well, and tint the lenses rather than turn it up. Then `Comfort.white` **0.6** (white at 60% light; everything under 30% is untouched). |
| **Depth** | E: strain comes when eyes converge at one distance and focus at another, or when that changes [8]. | Both eyes get one picture, so depth is fixed by the glasses and never changes. Distance in Horizon only changes size. Do not add stereo depth. |
| **Height** | E: at desks, 15 to 20° below eye level is advised [9], and 15° was liked better than 30° or 45° (10 people) [10]. Nothing on glasses, where the head must turn along. | J: middle of the main monitor 5 to 10° below level; others beside it, not above. Recentring puts it where the wearer looks, so look slightly down. |
| **Size** | The view is 42 × 27°. | J: what is read all day should fit: 1.2 m at 1.6 m is 41° wide. Larger needs constant head turns. |
| **Curve** | E, from search summaries only: less eye pain on a 1000R monitor than on a flat one [15]; proofreading fastest when the radius equals the viewing distance [16]. Nothing on glasses. | Offered, **off**, until someone has worn it for a day. |
| **Lean** | J, from our own measurement: at 20° text at the far edge is 9.9′ high instead of 11.9′. | Offered up to 20° each way, **off**. |
| **Blue light** | E: filters do not reduce eye strain in the short term (17 trials, 619 people); no answer on sleep [11]. | `Comfort.warmth` exists for taste, **off**. Never call it healthy. |
| **Breaks** | E: reminders every 20 minutes lessened strain in 29 people while they lasted [12]; 20-second breaks did nothing for 30 others [13]. | J: offer a quiet reminder, off by default. Minutes away help more than seconds. |
| **Flicker** | E: in eye movements, flicker is seen far above 1000 Hz [14]. Whether the 1S dims by flicker is not known. | Film the lens at 1/8000 s at low and full brightness: bands mean it does; then dim with `Comfort.white` instead. |

**In the drawing code**, each a parameter of `Compositor.encode`, all off unless asked: `Comfort.white` ("Softer white pages", 0.6), `Comfort.warmth` (not offered: the glasses' own Colour does that). Always on: the
steadier text filter, soft monitor edges, a faint instead of a bright edge light.

Sources: 1 Legge and Bigelow 2011, [J Vis 11(5):8](https://pmc.ncbi.nlm.nih.gov/articles/PMC3428264). 2 [arXiv 2601.02829](https://arxiv.org/abs/2601.02829).
3 Wilmott et al. 2022, [Perceptibility of jitter in AR](https://research.facebook.com/file/636244774649451/Perceptibility-of-Jitter-in-Augmented-Reality-Head-Mounted-Displays.pdf).
4 Levulis et al. 2025, [arXiv 2504.16295](https://arxiv.org/abs/2504.16295). 5 Penner et al. 2026, [arXiv 2603.15796](https://arxiv.org/abs/2603.15796).
6 Kim et al. 2019, [dark mode on see-through displays](https://doi.org/10.1145/3357251.3357584). 7 Benedetto et al. 2014, [Comput Hum Behav](https://lead.ube.fr/wp-content/uploads/2023/09/Benedetto_et_al._2014.pdf).
8 Shibata et al. 2011, [J Vis 11(8):11](https://doi.org/10.1167/11.8.11). 9 [OSHA](https://www.osha.gov/etools/computer-workstations/components/monitors).
10 [PubMed 19289868](https://pubmed.ncbi.nlm.nih.gov/19289868/). 11 Singh et al. 2023, [Cochrane CD013244](https://www.cochrane.org/evidence/CD013244).
12 [PubMed 35963776](https://pubmed.ncbi.nlm.nih.gov/35963776/). 13 Johnson and Rosenfield 2023, [PubMed 36473088](https://pubmed.ncbi.nlm.nih.gov/36473088/).
14 [US Department of Energy, phantom array](https://www.energy.gov/eere/ssl/articles/temporal-light-modulation-phantom-array-visibility-measure).
15 [PLoS ONE 2016](https://pmc.ncbi.nlm.nih.gov/articles/PMC5049768). 16 [core.ac.uk 151737459](https://core.ac.uk/download/151737459).
Read in full or searched through: 1 to 3, 5 to 7. Abstract only: 4, 8, 10, 12, 13. Search summary only: 9, 11, 14 to 16.
