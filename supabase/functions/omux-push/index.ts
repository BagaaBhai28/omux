import { createClient } from "npm:@supabase/supabase-js@2";
import { GoogleAuth } from "npm:google-auth-library@10";
import { handlePush, type PushDependencies } from "./handler.ts";

const root = Deno.env.get("SUPABASE_URL")!;
const serviceKey = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!;
const publicKey = Deno.env.get("SUPABASE_ANON_KEY")!;
const admin = createClient(root, serviceKey, {
  auth: { persistSession: false },
});
const rawCredentials = Deno.env.get("OMUX_FIREBASE_SERVICE_ACCOUNT");
const credentials = rawCredentials ? JSON.parse(rawCredentials) : null;
const googleAuth = credentials
  ? new GoogleAuth({
    credentials,
    scopes: ["https://www.googleapis.com/auth/firebase.messaging"],
  })
  : null;

const dependencies: PushDependencies = {
  async authenticate(token) {
    const client = createClient(root, publicKey, {
      auth: { persistSession: false },
    });
    const { data: { user }, error } = await client.auth.getUser(token);
    return error || !user ? null : user.id;
  },
  async register(owner, token) {
    const { data, error } = await admin.rpc("omux_register_push", {
      p_owner: owner,
      p_token: token,
    });
    if (error) throw error;
    return data === true;
  },
  async remove(owner, token) {
    const { error } = await admin.from("omux_push_registrations")
      .delete().eq("owner_id", owner).eq("token", token);
    return !error;
  },
  async claim(owner, device, event) {
    const { data, error } = await admin.rpc("omux_claim_push", {
      p_owner: owner,
      p_device: device,
      p_event: event,
    });
    if (error) throw error;
    return data;
  },
  delivery: googleAuth
    ? {
      getAccessToken: () => googleAuth.getAccessToken(),
      send: (accessToken, message) =>
        fetch(
          `https://fcm.googleapis.com/v1/projects/${credentials.project_id}/messages:send`,
          {
            method: "POST",
            headers: {
              Authorization: `Bearer ${accessToken}`,
              "Content-Type": "application/json",
            },
            body: JSON.stringify({ message }),
            signal: AbortSignal.timeout(8000),
          },
        ),
    }
    : null,
};

Deno.serve((request) => handlePush(request, dependencies));
