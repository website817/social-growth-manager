const COOKIE_NAME = "__Host-sgm_session";
const SESSION_DAYS = 7;
const ITERATIONS = 100000;

function json(data, status = 200, headers = {}) {
  return Response.json(data, { status, headers });
}

function randomId() {
  return crypto.randomUUID();
}

function bytesToHex(bytes) {
  return Array.from(new Uint8Array(bytes))
    .map(b => b.toString(16).padStart(2, "0"))
    .join("");
}

function hexToBytes(hex) {
  return new Uint8Array(hex.match(/.{2}/g).map(x => parseInt(x, 16)));
}

async function hashPassword(password, saltHex) {
  const salt = saltHex ? hexToBytes(saltHex) : crypto.getRandomValues(new Uint8Array(16));
  const key = await crypto.subtle.importKey(
    "raw",
    new TextEncoder().encode(password),
    "PBKDF2",
    false,
    ["deriveBits"]
  );

  const result = await crypto.subtle.deriveBits(
    { name: "PBKDF2", salt, iterations: ITERATIONS, hash: "SHA-256" },
    key,
    256
  );

  return { salt: bytesToHex(salt), hash: bytesToHex(result) };
}

function cookie(value, maxAge) {
  return `${COOKIE_NAME}=${value}; Path=/; HttpOnly; Secure; SameSite=Strict; Max-Age=${maxAge}`;
}

function getSessionId(request) {
  const cookies = request.headers.get("Cookie") || "";
  const match = cookies.match(new RegExp(`(?:^|;\\s*)${COOKIE_NAME}=([^;]+)`));
  return match ? match[1] : null;
}

async function requireUser(request, env) {
  const sessionId = getSessionId(request);
  if (!sessionId) return null;

  return env.DB.prepare(`
    SELECT users.id, users.name, users.email, users.role
    FROM sessions
    JOIN users ON users.id = sessions.user_id
    WHERE sessions.id = ? AND sessions.expires_at > CURRENT_TIMESTAMP
      AND users.status = 'active'
  `).bind(sessionId).first();
}

async function handleAuth(request, env, url) {
  if (request.method !== "POST" && url.pathname !== "/api/auth/me") {
    return json({ success: false, error: "Method not allowed" }, 405);
  }

  if (request.method === "POST") {
    const origin = request.headers.get("Origin");
    if (origin && origin !== url.origin) {
      return json({ success: false, error: "Invalid request origin" }, 403);
    }
  }

  if (url.pathname === "/api/auth/register") {
    let body;
    try { body = await request.json(); }
    catch { return json({ success: false, error: "Invalid JSON" }, 400); }

    const name = String(body.name || "").trim();
    const email = String(body.email || "").trim().toLowerCase();
    const password = String(body.password || "");

    if (name.length < 2 || name.length > 80) {
      return json({ success: false, error: "Name must be 2–80 characters" }, 400);
    }
    if (!/^[^\s@]+@[^\s@]+\.[^\s@]+$/.test(email) || email.length > 254) {
      return json({ success: false, error: "Enter a valid email address" }, 400);
    }
    if (password.length < 12 || password.length > 128) {
      return json({ success: false, error: "Password must be 12–128 characters" }, 400);
    }

    const existing = await env.DB.prepare(
      "SELECT id FROM users WHERE email = ?"
    ).bind(email).first();

    if (existing) {
      return json({ success: false, error: "An account with this email already exists" }, 409);
    }

    const id = randomId();
    const credentials = await hashPassword(password);

    await env.DB.prepare(`
      INSERT INTO users (id, name, email, password_hash, role, status)
      VALUES (?, ?, ?, ?, 'user', 'active')
    `).bind(id, name, email, `${ITERATIONS}:${credentials.salt}:${credentials.hash}`).run();

    const sessionId = randomId();
    await env.DB.prepare(`
      INSERT INTO sessions (id, user_id, expires_at)
      VALUES (?, ?, datetime('now', '+${SESSION_DAYS} days'))
    `).bind(sessionId, id).run();

    return json({
      success: true,
      message: "Account created successfully",
      user: { id, name, email, role: "user" }
    }, 201, { "Set-Cookie": cookie(sessionId, SESSION_DAYS * 86400) });
  }

  if (url.pathname === "/api/auth/login") {
    let body;
    try { body = await request.json(); }
    catch { return json({ success: false, error: "Invalid JSON" }, 400); }

    const email = String(body.email || "").trim().toLowerCase();
    const password = String(body.password || "");

    const user = await env.DB.prepare(`
      SELECT id, name, email, password_hash, role, status
      FROM users WHERE email = ?
    `).bind(email).first();

    if (!user || user.status !== "active") {
      return json({ success: false, error: "Invalid email or password" }, 401);
    }

    const [iterations, salt, expected] = user.password_hash.split(":");
    if (Number(iterations) !== ITERATIONS || !salt || !expected) {
      return json({ success: false, error: "Account credentials need secure reset" }, 401);
    }

    const actual = await hashPassword(password, salt);
    if (actual.hash !== expected) {
      return json({ success: false, error: "Invalid email or password" }, 401);
    }

    const sessionId = randomId();
    await env.DB.prepare(`
      INSERT INTO sessions (id, user_id, expires_at)
      VALUES (?, ?, datetime('now', '+${SESSION_DAYS} days'))
    `).bind(sessionId, user.id).run();

    return json({
      success: true,
      message: "Login successful",
      user: { id: user.id, name: user.name, email: user.email, role: user.role }
    }, 200, { "Set-Cookie": cookie(sessionId, SESSION_DAYS * 86400) });
  }

  if (url.pathname === "/api/auth/logout") {
    const sessionId = getSessionId(request);
    if (sessionId) {
      await env.DB.prepare("DELETE FROM sessions WHERE id = ?").bind(sessionId).run();
    }
    return json({ success: true, message: "Logged out" }, 200, {
      "Set-Cookie": cookie("", 0)
    });
  }

  if (url.pathname === "/api/auth/me") {
    const user = await requireUser(request, env);
    if (!user) return json({ success: false, error: "Not authenticated" }, 401);
    return json({ success: true, user });
  }

  return json({ success: false, error: "Not found" }, 404);
}

export default {
  async fetch(request, env) {
    const url = new URL(request.url);

    if (url.pathname === "/api/health") {
      return json({
        success: true,
        application: "Social Growth Manager Pro",
        status: "online"
      });
    }

    if (url.pathname.startsWith("/api/auth/")) {
      try {
        return await handleAuth(request, env, url);
      } catch (error) {
        console.error("Authentication error:", error);
        return json({ success: false, error: "Authentication service error", details: String(error?.message || error) }, 500);
      }
    }


    // SOCIAL_GROWTH_ADMIN_API
    if (url.pathname.startsWith("/api/admin/")) {
      if (request.method !== "GET" && request.method !== "POST") {
        return json({ success: false, error: "Method not allowed" }, 405);
      }

      const admin = await requireUser(request, env);
      if (!admin) {
        return json({ success: false, error: "Not authenticated" }, 401);
      }

      if (admin.role !== "admin") {
        return json({ success: false, error: "Administrator access required" }, 403);
      }

      if (url.pathname === "/api/admin/overview" && request.method === "GET") {
        const [users, active, suspended, subscriptions, payments, connections] =
          await Promise.all([
            env.DB.prepare("SELECT COUNT(*) AS total FROM users").first(),
            env.DB.prepare("SELECT COUNT(*) AS total FROM users WHERE status = 'active'").first(),
            env.DB.prepare("SELECT COUNT(*) AS total FROM users WHERE status = 'suspended'").first(),
            env.DB.prepare("SELECT COUNT(*) AS total FROM subscriptions").first(),
            env.DB.prepare("SELECT COUNT(*) AS total FROM payments").first(),
            env.DB.prepare("SELECT COUNT(*) AS total FROM social_connections").first()
          ]);

        return json({
          success: true,
          overview: {
            users: users.total,
            activeUsers: active.total,
            suspendedUsers: suspended.total,
            subscriptions: subscriptions.total,
            payments: payments.total,
            socialConnections: connections.total
          }
        });
      }

      if (url.pathname === "/api/admin/users" && request.method === "GET") {
        const result = await env.DB.prepare(
          "SELECT id, name, email, role, status, created_at FROM users ORDER BY created_at DESC LIMIT 200"
        ).all();

        return json({ success: true, users: result.results || [] });
      }

      if (url.pathname === "/api/admin/user-status" && request.method === "POST") {
        let body;
        try {
          body = await request.json();
        } catch {
          return json({ success: false, error: "Invalid JSON" }, 400);
        }

        const userId = String(body.userId || "");
        const status = String(body.status || "");

        if (!userId || !["active", "suspended"].includes(status)) {
          return json({ success: false, error: "Invalid user or status" }, 400);
        }

        if (userId === admin.id) {
          return json({ success: false, error: "You cannot suspend your own account" }, 400);
        }

        const result = await env.DB.prepare(
          "UPDATE users SET status = ? WHERE id = ? AND role != 'admin'"
        ).bind(status, userId).run();

        if (!result.meta || result.meta.changes === 0) {
          return json({ success: false, error: "User not found or cannot be modified" }, 404);
        }

        return json({ success: true, message: "User status updated" });
      }

      return json({ success: false, error: "Admin endpoint not found" }, 404);
    }

    return env.ASSETS.fetch(request);
  }
};
