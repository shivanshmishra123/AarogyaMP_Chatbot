# Emergency Keywords — Approved and Active

> **Status: clinician-approved and active (2026-12-10).**
> The approved phrases are now in `server/app/data/emergency_rules.yaml` under
> `keywords_en_extra`, `keywords_hi`, and `keywords_hinglish`, and are matched by
> the deterministic rule engine.
>
> Any **new or changed** phrase still requires clinician re-review and the
> regression tests in `server/tests/test_emergency_rule_engine.py` to pass.
>
> The vital-sign thresholds in that file remain developer test values; they are
> a separate clinical question and still need sign-off.

## Why this matters

The deterministic rule engine runs before the LLM and is the only component allowed
to declare `EMERGENCY`. Today it matches English phrases only. A Hindi speaker saying
“सांस नहीं आ रही” will not trigger the keyword rule even though the English phrase
“cannot breathe” would.

A better LLM does **not** fix this: the LLM is forbidden from declaring EMERGENCY.

## Candidate English phrases (review expansions)

Current active list:

- `severe chest pain`
- `unconscious`
- `cannot breathe`
- `severe bleeding`
- `stroke`

Candidate additions:

- `crushing chest pain`
- `chest pressure`
- `chest tightness` *(broad — clinician should decide)*
- `can't breathe`
- `cannot breathe properly`
- `difficulty breathing`
- `shortness of breath` *(broad — clinician should decide)*
- `gasping for air`
- `blue lips`
- `passed out`
- `loss of consciousness`
- `unresponsive`
- `heavy bleeding`
- `bleeding won't stop`
- `coughing blood`
- `vomiting blood`
- `face drooping`
- `slurred speech`
- `sudden weakness on one side`
- `seizure`
- `convulsions`
- `suicidal`
- `overdose`

## Candidate Hindi phrases (Devanagari)

- `सीने में तेज़ दर्द`
- `सीने में तेज दर्द`
- `सीने में दबाव`
- `सीने में भारीपन`
- `सांस नहीं आ रही`
- `सांस लेने में कठिनाई`
- `सांस लेने में तकलीफ`
- `दम घुट रहा है`
- `होंठ नीले पड़ रहे हैं`
- `बेहोश`
- `बेहोशी`
- `अचानक बेहोश`
- `गंभीर रक्तस्राव`
- `बहुत ज्यादा खून बह रहा है`
- `खून बंद नहीं हो रहा`
- `खून की उल्टी`
- `खांसी में खून`
- `चेहरा टेढ़ा हो गया`
- `बोली लड़खड़ा रही है`
- `शरीर के एक तरफ अचानक कमजोरी`
- `लकवा`
- `स्ट्रोक`
- `दौरा`
- `मिर्गी का दौरा`
- `आत्महत्या`
- `जहर खा लिया`
- `ओवरडोज़`

## Candidate Hinglish phrases (Latin script)

- `seene me tez dard`
- `seene mein dard`
- `seene me dabav`
- `saans nahi aa rahi`
- `saans lene me dikkat`
- `saans lene me taklif`
- `dam ghut raha`
- `hoth neele`
- `behosh`
- `behoshi`
- `bahut khoon beh raha`
- `khoon band nahi ho raha`
- `khoon ki ulti`
- `khansi me khoon`
- `chehra tedha`
- `boli ladkhadana`
- `ek side weakness`
- `lakwa`
- `stroke`
- `daura`
- `mirgi`
- `suicide`
- `zeher kha liya`
- `overdose`

## Activation record

The approved phrases were added under `keywords_en_extra`, `keywords_hi`, and
`keywords_hinglish` in `server/app/data/emergency_rules.yaml` on 2026-12-10.
Regression tests in `server/tests/test_emergency_rule_engine.py` cover all three
lists.

Any future addition or wording change requires:

1. clinician re-review;
2. adding the term to the appropriate list;
3. `pytest server/tests/test_emergency_rule_engine.py` plus all personas;
4. a DEVLOG note recording the new sign-off.
