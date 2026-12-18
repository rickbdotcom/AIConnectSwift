# AI Connect example app

A map app for iPhone and CarPlay that finds interesting places around you, or around the area the map shows,
and reads them aloud. The user's own OpenRouter or TensorPass account, through the `AIConnect` package two folders
up, picks the places (answering in JSON, positions included) and writes what the app says about each one. The app
takes the AI's answers as they are, so finding places needs the user signed in, and positions are as good as the
model's knowledge.

- iPhone: tap **Find interesting places**, then a place in the list or on the map. Its page opens and is read aloud.
- CarPlay: tap **Nearby**, then a place, and it is read aloud. **Stop** ends the reading.
- Routes: plan a driving route with **Route** (or **Route here** on a place's page), then **Along the route**
  (**Along your route** in CarPlay) lists interesting places within a few kilometers of it, in the order you pass them.
  The app draws the route but gives no turn-by-turn guidance; **Directions** on a place's page opens Apple Maps for that.

CarPlay runs as a driving task app (`com.apple.developer.carplay-driving-task`), under the bundle id
`com.rickb.whereami`, which has that entitlement. Driving task apps get list templates but no map of their own,
so the car shows lists and routes are planned on the iPhone. It is set up in the Info.plist scene manifest and
`CarPlaySceneDelegate.swift`. Try it in Simulator under I/O > External Displays > CarPlay.

The sign in's `apple-app-site-association` lists `49EPV242BD.com.rickb.whereami` (that app id's prefix, used on a
device) and `M2A5Q8WGD8.com.rickb.whereami` (the team id, used in Simulator).

Open `AIConnectExample.xcodeproj` in Xcode and run it on an iPhone simulator or device (iOS 17.4 or later).

## Before the sign in works

The sign in comes back to an https address of a domain you own, through `ASWebAuthenticationSession`.

1. In `AIConnectExample/Config.swift`, set `redirect` to an address on your domain, such as
   `https://yourapp.example/aiconnect/callback`.
2. In `AIConnectExample.entitlements`, change `webcredentials:yourapp.example` to your domain.
3. Set your team and a bundle id of your own under Signing & Capabilities.
4. Serve this file (for rickb.com it is ready in `well-known/apple-app-site-association`) at `https://<your domain>/.well-known/apple-app-site-association`:

   ```json
   { "webcredentials": { "apps": ["<TEAM ID>.<bundle id>"] } }
   ```

Not checked yet: whether OpenRouter accepts a universal link as its `callback_url`.

## TensorPass

The TensorPass button stays off until `Config.tensorPassSiteKey` holds your site key, made at
https://plan.tensorpass.app/sites for the domain of `redirect` (rickb.com). Its requests send that domain as their
`Origin`, as a browser on the site would, and the token renews by itself. A TensorPass account without a plan
gets a message to subscribe at tensorpass.app.

## Tools

Set `mcp` in `Config.swift` to your MCP server and the model can call its tools. A tool without
`readOnlyHint` asks the user first, in an alert that shows its arguments.
