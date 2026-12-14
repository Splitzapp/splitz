// The splitz.fyi Worker: serves the apple-app-site-association that lets the
// Splitz iOS app claim https://splitz.fyi/zeconnect/return as a Universal
// Link (zeconnect CONNECT §2.2: the link a wallet on the same phone opens to
// wake Splitz or hand back its answer), and lets a Vizor built with
// VIZOR_DEEPLINK_HOST=splitz.fyi claim https://splitz.fyi/zeconnect/pair, the
// link Splitz hands it an offer on (CONNECT §2.1), in a Splitz build given
// SPLITZ_DEV_VIZOR_LINK=https://splitz.fyi. Every other request is a 404.
//
// The fragment of a return or wake link is never sent to a server, so this
// Worker sees no part of a pairing even when iOS opens the link in a browser.
//
// Format: Apple, "Supporting associated domains" and the applinks `details`
// and `components` keys. Served at /.well-known/apple-app-site-association,
// over https, with no redirect. The app ID is the team prefix and bundle id of
// app/ios/Runner.xcodeproj (DEVELOPMENT_TEAM, PRODUCT_BUNDLE_IDENTIFIER).
//
// Deployed by hand on the Cloudflare account holding the splitz.fyi zone, as a
// Worker with the custom domain splitz.fyi; app/links/test.mjs checks it.

export const APP_ID = "PR82Z455DB.app.splitz.splitzApp";

// Vizor's bundle id under its own team and under this app's team: a build
// keeps whichever DEVELOPMENT_TEAM it is signed with.
export const VIZOR_APP_IDS = ["SZTB68DXM4.com.keplr.vizor", "PR82Z455DB.com.keplr.vizor"];

export const ASSOCIATION = {
  applinks: {
    details: [
      {
        appIDs: [APP_ID],
        components: [{ "/": "/zeconnect/return", comment: "zeconnect §2.2 return and wake" }],
      },
      {
        appIDs: VIZOR_APP_IDS,
        components: [{ "/": "/zeconnect/pair", comment: "zeconnect §2.1 handoff; the offer is in the fragment" }],
      },
    ],
  },
};

export default {
  async fetch(request) {
    const url = new URL(request.url);
    if (url.pathname !== "/.well-known/apple-app-site-association") {
      return new Response(null, { status: 404 });
    }
    if (request.method !== "GET" && request.method !== "HEAD") {
      return new Response(null, { status: 405, headers: { Allow: "GET, HEAD" } });
    }
    return new Response(request.method === "HEAD" ? null : JSON.stringify(ASSOCIATION), {
      headers: { "Content-Type": "application/json", "Cache-Control": "max-age=3600" },
    });
  },
};
