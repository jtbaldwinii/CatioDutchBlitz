import webpush from "npm:web-push@3.6.7";

const projectUrl = Deno.env.get("SUPABASE_URL");
const serviceKey = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY");
const dispatchSecret = Deno.env.get("CATIO_PUSH_DISPATCH_SECRET");
const publicKey = Deno.env.get("CATIO_VAPID_PUBLIC_KEY");
const privateKey = Deno.env.get("CATIO_VAPID_PRIVATE_KEY");
const subject = "https://games.catioresort.com/";
const endpointPattern = /^https:\/\/(fcm\.googleapis\.com|web\.push\.apple\.com|updates\.push\.services\.mozilla\.com)\/[A-Za-z0-9_~./:%+?=&-]+$/;

interface Delivery {
  game_id: string;
  version: number;
  endpoint: string;
  p256dh: string;
  auth_key: string;
}

async function rpc(name: string, body: Record<string, string> = {}) {
  if (!projectUrl || !serviceKey) throw new Error("Database service is unavailable");
  const response = await fetch(`${projectUrl}/rest/v1/rpc/${name}`, {
    method: "POST",
    headers: {
      apikey: serviceKey,
      Authorization: `Bearer ${serviceKey}`,
      "Content-Type": "application/json",
    },
    body: JSON.stringify(body),
    signal: AbortSignal.timeout(8000),
  });
  if (!response.ok) throw new Error(`Database request failed (${response.status})`);
  return response.text();
}

Deno.serve(async (request) => {
  if (request.method !== "POST") return new Response(null, { status: 405 });
  if (!dispatchSecret || request.headers.get("Authorization") !== `Bearer ${dispatchSecret}`) {
    return new Response(null, { status: 401 });
  }
  if (!publicKey || !privateKey) return new Response(null, { status: 503 });
  try {
    const deliveries: Delivery[] = JSON.parse(await rpc("catio_claim_turn_push"));
    const delivered = await Promise.allSettled(deliveries.map(async (delivery) => {
      if (!endpointPattern.test(delivery.endpoint)) return;
      const subscription = {
        endpoint: delivery.endpoint,
        keys: { p256dh: delivery.p256dh, auth: delivery.auth_key },
      };
      const message = JSON.stringify({ game: delivery.game_id, version: delivery.version });
      try {
        await webpush.sendNotification(subscription, message, {
          TTL: 30,
          timeout: 6500,
          vapidDetails: { subject, publicKey, privateKey },
        });
      } catch (error) {
        const status = (error as { statusCode?: number }).statusCode;
        if (status !== 404 && status !== 410) throw new Error("Push delivery failed");
        await rpc("catio_remove_turn_push", {
          push_endpoint: delivery.endpoint,
          push_key: delivery.p256dh,
        });
      }
    }));
    const failures = delivered.filter(result => result.status === "rejected").length;
    if (failures) console.warn("Turn push deliveries failed:", failures);
    return Response.json({ claimed: deliveries.length, failures });
  } catch {
    console.error("Could not process the turn notification queue");
    return new Response(null, { status: 503 });
  }
});
