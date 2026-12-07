import { Buffer } from "node:buffer";
import {
  AppStoreServerAPIClient, Environment, GetTransactionHistoryVersion, InAppOwnershipType,
  SignedDataVerifier, Type, VerificationException, VerificationStatus,
  type JWSTransactionDecodedPayload,
} from "npm:@apple/app-store-server-library@3.1.0";
import { adminClient } from "./common.ts";

export class InvalidApplePayload extends Error {}

function required(name: string): string {
  const value = Deno.env.get(name);
  if (!value) throw new Error(`Missing configuration: ${name}`);
  return value;
}

export type AppStore = ReturnType<typeof configure>;
let cached: AppStore | undefined;
export const appStore = () => cached ??= configure();

function configure() {
  const environment = required("APP_STORE_ENVIRONMENT");
  if (environment !== Environment.PRODUCTION && environment !== Environment.SANDBOX) {
    throw new Error("APP_STORE_ENVIRONMENT must be Production or Sandbox");
  }

  const bundleId = required("APPLE_CLIENT_ID");
  const appAppleId = environment === Environment.PRODUCTION ? Number(required("APP_STORE_APPLE_ID")) : undefined;
  if (appAppleId !== undefined && (!Number.isSafeInteger(appAppleId) || appAppleId <= 0)) {
    throw new Error("APP_STORE_APPLE_ID must be the numeric App Store app ID");
  }
  const roots = required("APP_STORE_ROOT_CERTIFICATES").split(",").map((value) => Buffer.from(value.trim(), "base64"));
  const products = new Map([
    [required("APP_STORE_MONTHLY_PRODUCT_ID"), Type.AUTO_RENEWABLE_SUBSCRIPTION],
    [required("APP_STORE_ANNUAL_PRODUCT_ID"), Type.AUTO_RENEWABLE_SUBSCRIPTION],
    [required("APP_STORE_LIFETIME_PRODUCT_ID"), Type.NON_CONSUMABLE],
  ]);
  if (products.size !== 3) throw new Error("App Store product IDs must be distinct");

  return {
    environment,
    products,
    verifier: new SignedDataVerifier(roots, true, environment, bundleId, appAppleId),
    // Historical proofs can carry an expired signing certificate. Check the chain at
    // signing time, and use this proof only to locate fresh, independently verified API data.
    proofVerifier: new SignedDataVerifier(roots, false, environment, bundleId, appAppleId),
    api: () => new AppStoreServerAPIClient(
      required("APP_STORE_API_PRIVATE_KEY").replace(/\\n/g, "\n"),
      required("APP_STORE_API_KEY_ID"), required("APP_STORE_API_ISSUER_ID"), bundleId, environment,
    ),
  };
}

export const isInvalidPayload = (error: unknown) =>
  error instanceof InvalidApplePayload ||
  (error instanceof VerificationException && error.status !== VerificationStatus.RETRYABLE_VERIFICATION_FAILURE);

export async function signedField(req: Request, key: string): Promise<string> {
  const body = await req.json().catch(() => null);
  const value = body?.[key];
  if (typeof value !== "string" || !value || value.length > 48_000) throw new InvalidApplePayload();
  return value;
}

const uuid = /^[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}$/i;
const appleId = /^[0-9]{1,32}$/;

export function notificationId(value?: string): string {
  if (!value || !uuid.test(value)) throw new InvalidApplePayload();
  return value;
}

function date(value?: number): string {
  if (value === undefined || !Number.isSafeInteger(value) || value <= 0 || value > 253402300799999) {
    throw new InvalidApplePayload();
  }
  return new Date(value).toISOString();
}

export function normalize(store: AppStore, tx: JWSTransactionDecodedPayload) {
  const { productId, type, transactionId, originalTransactionId, appAccountToken } = tx;
  if (!productId || !type || store.products.get(productId) !== type || tx.inAppOwnershipType !== InAppOwnershipType.PURCHASED) {
    return null;
  }
  if (!transactionId || !appleId.test(transactionId) ||
      !originalTransactionId || !appleId.test(originalTransactionId) ||
      (appAccountToken !== undefined && !uuid.test(appAccountToken))) {
    throw new InvalidApplePayload();
  }

  const lifetime = type === Type.NON_CONSUMABLE;
  return {
    originalTransactionId,
    accountToken: appAccountToken?.toLowerCase(),
    row: {
      transaction_id: transactionId,
      product_id: productId,
      lifetime,
      expires_at: lifetime ? null : date(tx.expiresDate),
      revoked_at: tx.revocationDate === undefined ? null : date(tx.revocationDate),
      upgraded: tx.isUpgraded === true,
      signed_at: date(tx.signedDate),
    },
  };
}

type Purchase = NonNullable<ReturnType<typeof normalize>>;

export async function record(
  store: AppStore,
  notification: string | null,
  purchases: Purchase[],
  claimant: string | null = null,
) {
  const first = purchases[0];
  const accountToken = purchases.find((purchase) => purchase.accountToken)?.accountToken;
  const { data, error } = await adminClient().rpc("record_apple_purchase", {
    p_environment: store.environment,
    p_notification: notification,
    p_original_transaction: first?.originalTransactionId ?? null,
    p_account_token: accountToken ?? null,
    p_claimant: claimant,
    p_transactions: purchases.map((purchase) => purchase.row),
  });
  if (error) throw new Error(`Apple purchase persistence failed (${error.code})`);
  return data;
}

export async function currentLineage(store: AppStore, proof: Purchase) {
  const api = store.api();
  let revision: string | null = null;
  const results = new Map<string, Purchase>();
  const revisions = new Set<string>();
  while (true) {
    // V2 includes revoked transactions. Keep only the lineage authenticated by the proof.
    const page = await api.getTransactionHistory(proof.row.transaction_id, revision, {}, GetTransactionHistoryVersion.V2);
    for (const signed of page.signedTransactions ?? []) {
      const purchase = normalize(store, await store.verifier.verifyAndDecodeTransaction(signed));
      if (!purchase || purchase.originalTransactionId !== proof.originalTransactionId) continue;
      const previous = results.get(purchase.row.transaction_id);
      if (!previous || purchase.row.signed_at > previous.row.signed_at ||
          (purchase.row.signed_at === previous.row.signed_at && purchase.row.revoked_at)) {
        results.set(purchase.row.transaction_id, purchase);
      }
    }

    if (!page.hasMore) break;
    if (!page.revision || revisions.has(page.revision)) throw new Error("Invalid Apple history pagination");
    revision = page.revision;
    revisions.add(revision);
  }
  if (!results.has(proof.row.transaction_id)) throw new Error("Verified transaction missing from Apple history");
  return [...results.values()];
}
