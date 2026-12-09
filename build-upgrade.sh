#!/data/data/com.termux/files/usr/bin/bash
set -e

echo "======================================"
echo " SOCIAL GROWTH MANAGER PRO UPGRADE"
echo "======================================"

# 1. Backup existing files
BACKUP="backups/upgrade-$(date +%Y%m%d-%H%M%S)"
mkdir -p "$BACKUP"
cp src/index.js "$BACKUP/index.js"
cp public/index.html "$BACKUP/index.html"
cp database/schema.sql "$BACKUP/schema.sql"

echo "[1/7] Existing files backed up."

# 2. Add protected admin APIs
python3 - <<'PY'
from pathlib import Path

p = Path("src/index.js")
s = p.read_text()

marker = "    return env.ASSETS.fetch(request);"

if "SOCIAL_GROWTH_ADMIN_API" in s:
    print("Admin APIs already exist; skipping backend insertion.")
else:
    if marker not in s or "async function requireUser" not in s:
        raise SystemExit("Worker structure did not match. No backend changes made.")

    code = '''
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

'''
    s = s.replace(marker, code + marker, 1)
    p.write_text(s)
    print("Protected admin APIs added.")

PY

# 3. Create customer dashboard
cat > public/dashboard.html <<'HTML'
<!DOCTYPE html>
<html lang="en">
<head>
<meta charset="UTF-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>Customer Dashboard | Social Growth Manager Pro</title>
<style>
*{box-sizing:border-box}body{margin:0;background:#08111f;color:#edf3ff;font-family:Arial,sans-serif}
header{padding:20px;background:#111e33;display:flex;justify-content:space-between;align-items:center}
main{max-width:1100px;margin:30px auto;padding:15px}
h1{font-size:28px}.muted{color:#a8b7cc}
.grid{display:grid;grid-template-columns:repeat(auto-fit,minmax(230px,1fr));gap:18px}
.card{background:#14243b;padding:22px;border-radius:14px;margin-bottom:18px}
button{background:#2479ee;color:white;border:0;padding:11px 16px;border-radius:8px;cursor:pointer}
input,textarea{width:100%;padding:12px;margin:8px 0;background:#0b1729;color:white;border:1px solid #344966;border-radius:8px}
textarea{min-height:110px}a{color:#76b4ff}
.tag{display:inline-block;background:#203b60;padding:8px;margin:4px;border-radius:8px}
</style>
</head>
<body>
<header><strong>SOCIAL GROWTH MANAGER PRO</strong><button id="logout">Logout</button></header>
<main>
<h1>Customer Dashboard</h1>
<p class="muted" id="welcome">Checking your account...</p>

<div class="grid">
<div class="card"><h3>Social Accounts</h3><p>Connect your social profiles using official platform authorization.</p><p class="muted">Integration setup coming next.</p></div>
<div class="card"><h3>Content Studio</h3><p>Create and save content drafts for your social media.</p><a href="#studio">Open workspace</a></div>
<div class="card"><h3>Post Scheduler</h3><p>Prepare content and plan your publishing dates.</p><p class="muted">Automatic publishing requires platform API approval.</p></div>
<div class="card"><h3>Growth Analytics</h3><p>Performance reports will appear here after connecting supported accounts.</p></div>
</div>

<section class="card" id="studio">
<h2>Content Studio</h2>
<label>Post content</label>
<textarea id="post" placeholder="Write your social media post..."></textarea>
<button id="save">Save Draft</button>
<p id="saveMessage" class="muted"></p>
<h3>Saved Drafts</h3>
<div id="drafts"></div>
</section>

<section class="card">
<h2>Hashtag Generator</h2>
<input id="topic" placeholder="Enter a topic, e.g. Kenyan business">
<button id="generate">Generate Hashtags</button>
<p id="hashtags"></p>
</section>

<section class="card">
<h2>Account</h2>
<p id="account"></p>
<a href="/">Return to homepage</a>
</section>
</main>

<script>
const api = async (path, options={}) => {
  const response = await fetch(path, {
    credentials:"same-origin",
    ...options,
    headers:{"Content-Type":"application/json",...(options.headers||{})}
  });
  return response.json();
};

async function loadAccount(){
  try{
    const result=await api("/api/auth/me");
    if(!result.success || !result.user){
      location.href="/";
      return;
    }
    document.getElementById("welcome").textContent="Welcome, "+result.user.name;
    document.getElementById("account").textContent=result.user.name+" | "+result.user.email;
  }catch(e){
    document.getElementById("welcome").textContent="Unable to load account.";
  }
}

function renderDrafts(){
  const drafts=JSON.parse(localStorage.getItem("sgm_drafts")||"[]");
  const box=document.getElementById("drafts");
  box.replaceChildren();
  drafts.forEach((draft,index)=>{
    const item=document.createElement("div");
    item.className="card";
    const content=document.createElement("p");
    content.textContent=draft.text;
    const remove=document.createElement("button");
    remove.textContent="Delete";
    remove.onclick=()=>{
      drafts.splice(index,1);
      localStorage.setItem("sgm_drafts",JSON.stringify(drafts));
      renderDrafts();
    };
    item.append(content,remove);
    box.append(item);
  });
}

document.getElementById("save").onclick=()=>{
  const text=document.getElementById("post").value.trim();
  if(!text)return;
  const drafts=JSON.parse(localStorage.getItem("sgm_drafts")||"[]");
  drafts.unshift({text,date:new Date().toISOString()});
  localStorage.setItem("sgm_drafts",JSON.stringify(drafts));
  document.getElementById("post").value="";
  document.getElementById("saveMessage").textContent="Draft saved on this device.";
  renderDrafts();
};

document.getElementById("generate").onclick=()=>{
  const topic=document.getElementById("topic").value.trim();
  if(!topic)return;
  const words=topic.toLowerCase().replace(/[^a-z0-9 ]/g,"").split(/\s+/).filter(Boolean);
  const tags=[...new Set([
    ...words.map(x=>"#"+x),
    "#Kenya","#Growth","#Success","#DigitalMarketing","#SocialMedia"
  ])];
  document.getElementById("hashtags").textContent=tags.join(" ");
};

document.getElementById("logout").onclick=async()=>{
  await api("/api/auth/logout",{method:"POST",body:"{}"});
  location.href="/";
};

loadAccount();
renderDrafts();
</script>
</body>
</html>
HTML

# 4. Create admin dashboard
cat > public/admin.html <<'HTML'
<!DOCTYPE html>
<html lang="en">
<head>
<meta charset="UTF-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>Admin Dashboard | Social Growth Manager Pro</title>
<style>
*{box-sizing:border-box}body{margin:0;background:#08111f;color:#edf3ff;font-family:Arial,sans-serif}
header{background:#111e33;padding:20px;display:flex;justify-content:space-between}
main{max-width:1100px;margin:30px auto;padding:15px}
.grid{display:grid;grid-template-columns:repeat(auto-fit,minmax(160px,1fr));gap:15px}
.card{background:#14243b;padding:20px;border-radius:12px;margin-bottom:18px}
.metric{font-size:30px;font-weight:bold;color:#75b5ff}
button{padding:9px 13px;border:0;border-radius:7px;background:#2479ee;color:white;cursor:pointer}
table{width:100%;border-collapse:collapse;min-width:650px}
td,th{text-align:left;padding:12px;border-bottom:1px solid #344966}
.table-wrap{overflow-x:auto}
small{color:#a8b7cc}
</style>
</head>
<body>
<header><strong>SOCIAL GROWTH MANAGER PRO — ADMIN</strong><button id="logout">Logout</button></header>
<main>
<h1>Administration</h1>
<p id="message">Checking administrator access...</p>
<div class="grid" id="metrics"></div>
<section class="card">
<h2>User Management</h2>
<div class="table-wrap">
<table>
<thead><tr><th>Name</th><th>Email</th><th>Role</th><th>Status</th><th>Action</th></tr></thead>
<tbody id="users"></tbody>
</table>
</div>
</section>
<p><small>Payments and social publishing controls are not enabled yet.</small></p>
</main>
<script>
const api=async(path,options={})=>{
 const r=await fetch(path,{credentials:"same-origin",...options,
 headers:{"Content-Type":"application/json",...(options.headers||{})}});
 return r.json();
};

async function load(){
 try{
  const me=await api("/api/auth/me");
  if(!me.success || !me.user){location.href="/";return;}
  if(me.user.role!=="admin"){
   document.getElementById("message").textContent="Access denied. This account is not an administrator.";
   return;
  }
  document.getElementById("message").textContent="Administrator: "+me.user.email;
  const data=await api("/api/admin/overview");
  if(!data.success)throw Error(data.error||"Unable to load overview");
  const labels={
   "Total Users":data.overview.users,
   "Active Users":data.overview.activeUsers,
   "Suspended Users":data.overview.suspendedUsers,
   "Subscriptions":data.overview.subscriptions,
   "Payments":data.overview.payments,
   "Social Connections":data.overview.socialConnections
  };
  const metrics=document.getElementById("metrics");
  Object.entries(labels).forEach(([label,value])=>{
   const card=document.createElement("div");card.className="card";
   const title=document.createElement("p");title.textContent=label;
   const number=document.createElement("div");number.className="metric";number.textContent=value;
   card.append(title,number);metrics.append(card);
  });
  const result=await api("/api/admin/users");
  if(!result.success)throw Error(result.error||"Unable to load users");
  const body=document.getElementById("users");
  result.users.forEach(user=>{
   const row=document.createElement("tr");
   [user.name,user.email,user.role,user.status].forEach(value=>{
    const cell=document.createElement("td");cell.textContent=value||"";row.append(cell);
   });
   const cell=document.createElement("td");
   if(user.role!=="admin"){
    const button=document.createElement("button");
    button.textContent=user.status==="active"?"Suspend":"Activate";
    button.onclick=async()=>{
     const status=user.status==="active"?"suspended":"active";
     if(!confirm("Change this account to "+status+"?"))return;
     const update=await api("/api/admin/user-status",{method:"POST",body:JSON.stringify({userId:user.id,status})});
     alert(update.message||update.error);
     if(update.success)location.reload();
    };
    cell.append(button);
   }else{cell.textContent="Protected admin";}
   row.append(cell);body.append(row);
  });
 }catch(e){
  document.getElementById("message").textContent="Dashboard error: "+e.message;
 }
}
document.getElementById("logout").onclick=async()=>{
 await api("/api/auth/logout",{method:"POST",body:"{}"});location.href="/";
};
load();
</script>
</body>
</html>
HTML

# 5. Add dashboard links to homepage
python3 - <<'PY'
from pathlib import Path
p=Path("public/index.html")
s=p.read_text()
link='<div style="position:fixed;bottom:18px;right:18px;z-index:9999;display:flex;gap:8px"><a href="/dashboard.html" style="background:#2479ee;color:white;padding:12px;border-radius:9px;text-decoration:none">Dashboard</a></div>'
if 'href="/dashboard.html"' not in s:
    if "</body>" not in s:
        raise SystemExit("Homepage closing body tag not found.")
    s=s.replace("</body>",link+"</body>",1)
    p.write_text(s)
print("Homepage dashboard link ready.")
PY

# 6. Validate
echo "[6/7] Checking JavaScript and Git changes..."
node --check src/index.js
git diff --check

echo "Checking required files..."
test -f public/dashboard.html
test -f public/admin.html
grep -q "SOCIAL_GROWTH_ADMIN_API" src/index.js

# 7. Commit and push
git add src/index.js public/index.html public/dashboard.html public/admin.html build-upgrade.sh
git commit -m "Build customer and admin dashboards"
git push origin main

echo "======================================"
echo " BUILD AND PUSH COMPLETED"
echo "======================================"
echo "GitHub Actions will deploy to Cloudflare."
echo "Check deployment with:"
echo "gh run list --workflow deploy.yml --limit 1"
