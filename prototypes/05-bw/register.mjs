// Registers one synthetic account on the disposable test server.
// Reads {"server", "email", "password"} as JSON on stdin, so the master
// password is never an argument. Bitwarden's client-side key derivation:
// PBKDF2-SHA256 master key, HKDF-expanded enc/mac keys, a random user key
// and an RSA key pair, as type 2 EncStrings (AES-256-CBC + HMAC-SHA256).
import { pbkdf2Sync, createHmac, createCipheriv, randomBytes, generateKeyPairSync } from "node:crypto";

const ITERATIONS = 600000;

function hkdfExpand(prk, info, length) {
  let t = Buffer.alloc(0);
  let out = Buffer.alloc(0);
  for (let i = 1; out.length < length; i++) {
    t = createHmac("sha256", prk).update(Buffer.concat([t, Buffer.from(info), Buffer.from([i])])).digest();
    out = Buffer.concat([out, t]);
  }
  return out.subarray(0, length);
}

function encString(plain, encKey, macKey) {
  const iv = randomBytes(16);
  const c = createCipheriv("aes-256-cbc", encKey, iv);
  const ct = Buffer.concat([c.update(plain), c.final()]);
  const mac = createHmac("sha256", macKey).update(Buffer.concat([iv, ct])).digest();
  return `2.${iv.toString("base64")}|${ct.toString("base64")}|${mac.toString("base64")}`;
}

const chunks = [];
for await (const c of process.stdin) chunks.push(c);
const { server, email, password } = JSON.parse(Buffer.concat(chunks).toString("utf8"));

const masterKey = pbkdf2Sync(password, email.toLowerCase(), ITERATIONS, 32, "sha256");
const hash = pbkdf2Sync(masterKey, password, 1, 32, "sha256").toString("base64");
const stretchedEnc = hkdfExpand(masterKey, "enc", 32);
const stretchedMac = hkdfExpand(masterKey, "mac", 32);
const userKey = randomBytes(64);
const { publicKey, privateKey } = generateKeyPairSync("rsa", { modulusLength: 2048 });
const body = {
  email,
  name: email.split("@")[0],
  masterPasswordHash: hash,
  masterPasswordHint: null,
  key: encString(userKey, stretchedEnc, stretchedMac),
  kdf: 0,
  kdfIterations: ITERATIONS,
  keys: {
    publicKey: publicKey.export({ type: "spki", format: "der" }).toString("base64"),
    encryptedPrivateKey: encString(
      privateKey.export({ type: "pkcs8", format: "der" }),
      userKey.subarray(0, 32),
      userKey.subarray(32),
    ),
  },
};
async function post(path, payload) {
  const res = await fetch(`${server}${path}`, {
    method: "POST",
    headers: { "content-type": "application/json" },
    body: JSON.stringify(payload),
  });
  const text = await res.text();
  if (!res.ok) {
    console.error(`${path} ${email}: HTTP ${res.status} ${text.slice(0, 300)}`);
    process.exit(1);
  }
  return text;
}

// Vaultwarden 1.37 uses the two-step flow. Without mail configured, the
// first step returns the verification token in its body.
const token = (
  await post("/identity/accounts/register/send-verification-email", {
    email,
    name: body.name,
    receiveMarketingEmails: false,
  })
).replace(/^"|"$/g, "");
await post("/identity/accounts/register/finish", {
  email,
  emailVerificationToken: token,
  masterPasswordHash: body.masterPasswordHash,
  masterPasswordHint: null,
  userSymmetricKey: body.key,
  userAsymmetricKeys: body.keys,
  kdf: body.kdf,
  kdfIterations: body.kdfIterations,
});
console.log(`registered ${email}`);
