package main

// ---------------------------------------------------------------------------
// Workshop knobs
//
// These constants describe the behaviour of a given version of the app.
// Change them, commit, tag a new release and watch Kargo + Argo Rollouts
// promote (or roll back!) your new version.
// ---------------------------------------------------------------------------

// Color is displayed by the web UI. Change it on every release so you can
// *see* the traffic shifting between the stable and the canary versions.
// Any CSS color works: "royalblue", "#ff7f50", "rgb(46, 204, 113)"...
const Color = "royalblue"

// ErrorRate is the fraction (between 0 and 1) of requests to /api/info that
// answer with an HTTP 500. Set it to something like 0.5 to ship a "broken"
// version and let the canary analysis trigger an automatic rollback.
const ErrorRate = 0.0
