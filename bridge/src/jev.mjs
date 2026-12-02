// Jev (TypeSafe's System One model) for Phone Use: the judgments the operate loop needs, in one place. Jev answers;
// operate.mjs decides what to do with the answers.

export const JEV_URL = 'https://api.typesafe.ai/v1/systemone';
export const JEV_MODEL = 'jev-1.14.0';

/** Above it a Noul reads as yes. */
export const YES = 0.7;

/** The bridge's Jev settings: config.json "typesafe": {"key", "model"}, else TYPESAFE_API_KEY. null: no operate tool. */
export function jevSettings(cfg, env = process.env) {
  const t = cfg?.typesafe && typeof cfg.typesafe === 'object' ? cfg.typesafe : {};
  if (t.enabled === false) return null;
  const key = typeof t.key === 'string' && t.key.trim() ? t.key.trim() : env.TYPESAFE_API_KEY?.trim();
  return key ? { key, model: typeof t.model === 'string' && t.model ? t.model : JEV_MODEL, url: typeof t.url === 'string' && t.url ? t.url : JEV_URL } : null;
}

/** What Jev reads about the phone: the goal, what was done, and the screen as text (no values of secure fields). */
export function screenState(goal, screen, done) {
  return {
    goal,
    app: screen.appName || screen.app,
    steps_done: done.length ? done : ['none yet'],
    screen: {
      title: screen.title || '(no title)',
      ...(screen.alert ? { alert_shown: true } : {}),
      text: screen.texts,
      controls: screen.items.map(c => c.label + (c.value ? ' (' + c.value + ')' : '') + (c.selected ? ' [selected]' : '') + (c.disabled ? ' [disabled]' : '')),
    },
  };
}

/** One step's questions: is the goal reached, and for each action, is it the one to take now. */
export function stepQuestions(actions) {
  const q = {
    arrived: { type: 'noul', instructions: 'Has \`goal\` been fully achieved, as \`screen\` shows?',
      criteria: { true: 'The screen shows that what the goal asks for is done, or is already the way the goal wants it.', false: 'More has to be done on the phone before the goal is achieved.' } },
  };
  actions.forEach((a, i) => { q['a' + i] = { type: 'noul', instructions: 'Is this the best action to take right now to achieve \`goal\`: ' + a.what + '?' }; });
  return q;
}

export class JevError extends Error {}

/** One System One request; a failure is an error, never an answer. */
export async function askJev(settings, state, questions, { signal = null, fetchImpl = fetch } = {}) {
  const body = JSON.stringify({ model: settings.model, state, questions });
  for (let attempt = 0; ; attempt++) {
    let res, text;
    try {
      res = await fetchImpl(settings.url, { method: 'POST', body, signal: signal ? AbortSignal.any([signal, AbortSignal.timeout(20000)]) : AbortSignal.timeout(20000),
        headers: { Authorization: 'Bearer ' + settings.key, 'Content-Type': 'application/json' } });
      text = await res.text();
    } catch (e) {
      if (signal?.aborted) throw e;
      throw new JevError('Jev could not be reached: ' + e.message);
    }
    if ((res.status === 429 || res.status === 529) && attempt < 2) { await new Promise(r => setTimeout(r, 400 * 2 ** attempt)); continue; }
    if (!res.ok) throw new JevError('Jev answered HTTP ' + res.status + (res.status === 401 ? ' (check the TypeSafe key in the bridge config)' : ': ' + text.slice(0, 200)));
    let j;
    try { j = JSON.parse(text); } catch { throw new JevError('Jev answered something that is not JSON'); }
    if (!j?.answers) throw new JevError('Jev answered without answers');
    return { answers: j.answers, tokens: j.usage?.input_tokens ?? 0 };
  }
}
