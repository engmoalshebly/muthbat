import { optionsResponse } from "../_shared/cors.ts";
import { requireUser } from "../_shared/auth.ts";
import { sha256Hex } from "../_shared/crypto.ts";
import { errorResponse, json, readJson, requirePost } from "../_shared/http.ts";
import { serviceClient } from "../_shared/supabase.ts";
import {
  type BusinessInfo,
  buildStatementPdf,
  type CustomerInfo,
  type StatementHeader,
  type StatementItem,
  type StatementWatermark,
} from "./statement_pdf.ts";

type GenerateStatementRequest = {
  statementId?: string;
  scope?: "business_customer" | "customer_consolidated";
  businessCustomerId?: string;
  periodFrom?: string;
  periodTo?: string;
};

Deno.serve(async (request) => {
  const preflight = optionsResponse(request);
  if (preflight) return preflight;

  const methodError = requirePost(request);
  if (methodError) return methodError;

  try {
    const { user, client } = await requireUser(request);
    const body = await readJson<GenerateStatementRequest>(request).catch(() => ({} as GenerateStatementRequest));

    let statementId = body.statementId;

    // Step 1: If no statementId provided, create statement snapshot using database RPC
    if (!statementId) {
      const scope = body.scope ?? "business_customer";
      const periodFrom = body.periodFrom ?? new Date(Date.now() - 30 * 24 * 60 * 60 * 1000).toISOString();
      const periodTo = body.periodTo ?? new Date().toISOString();

      const { data: createdId, error: createError } = await client.rpc("create_statement", {
        p_scope: scope,
        p_business_customer_id: body.businessCustomerId ?? null,
        p_period_from: periodFrom,
        p_period_to: periodTo,
      });

      if (createError || !createdId) {
        console.error("create_statement RPC failed:", createError);
        throw new Error("statement_creation_failed");
      }
      statementId = createdId;
    } else {
      // Ownership check for a caller-supplied statementId, via the RLS-scoped
      // user client (SELECT policies on statements enforce party membership).
      // Must run before any service-client fetch. Returns 404 (not 403) to
      // prevent statement ID enumeration.
      const { data: allowed, error: accessError } = await client
        .from("statements")
        .select("id")
        .eq("id", statementId)
        .maybeSingle();
      if (accessError) throw accessError;
      if (!allowed) {
        return errorResponse(request, 404, "statement_not_found", "Statement snapshot not found.");
      }
    }

    const admin = serviceClient();

    // Step 2: Fetch Statement Header
    const { data: header, error: headerError } = await admin
      .from("statements")
      .select("*")
      .eq("id", statementId)
      .single();

    if (headerError || !header) {
      console.error("statement header fetch failed", {
        statementId,
        code: headerError?.code,
        message: headerError?.message,
      });
      return errorResponse(request, 404, "statement_not_found", "Statement snapshot not found.");
    }

    // Step 3: Fetch Statement Items. PostgREST caps each response (max_rows),
    // so read every page: a long statement must never lose its last rows
    // while its header totals still cover them.
    const pageSize = 1000;
    const items: StatementItem[] = [];
    for (let from = 0; ; from += pageSize) {
      const { data: page, error: itemsError } = await admin
        .from("statement_items")
        .select("*")
        .eq("statement_id", statementId)
        .order("item_order", { ascending: true })
        .range(from, from + pageSize - 1);
      if (itemsError) throw itemsError;
      items.push(...((page ?? []) as StatementItem[]));
      if (!page || page.length < pageSize) break;
    }

    // Step 4: Resolve Entity Names for Display
    let business: BusinessInfo = { name: "مُثبَت" };
    let businessLogo: { bytes: Uint8Array; extension: string } | null = null;
    let platformLogoBytes: Uint8Array | null = null;
    let customer: CustomerInfo = { name: `عميل (${header.customer_id.slice(0, 8)})` };

    const { data: platformLogoFile } = await admin.storage
      .from("business-assets")
      .download("platform/muthbat-icon.png");
    if (platformLogoFile) {
      platformLogoBytes = new Uint8Array(await platformLogoFile.arrayBuffer());
    }

    if (header.business_id) {
      const { data: businessRow } = await admin
        .from("businesses")
        .select("name,business_type,city,address,contact_phone_display,logo_path,timezone")
        .eq("id", header.business_id)
        .maybeSingle();
      if (businessRow) {
        business = {
          name: businessRow.name,
          businessType: businessRow.business_type,
          city: businessRow.city,
          address: businessRow.address,
          contactPhone: businessRow.contact_phone_display,
          timezone: businessRow.timezone,
        };
      }
      if (businessRow?.logo_path) {
        const { data: logoFile } = await admin.storage
          .from("business-assets")
          .download(businessRow.logo_path);
        if (logoFile) {
          businessLogo = {
            bytes: new Uint8Array(await logoFile.arrayBuffer()),
            extension: businessRow.logo_path.toLowerCase().endsWith(".png")
              ? "png"
              : "jpg",
          };
        }
      }
    }

    if (header.business_customer_id) {
      const { data: busCust } = await admin
        .from("business_customers")
        .select("local_display_name,local_note,customers(global_code)")
        .eq("id", header.business_customer_id)
        .maybeSingle();
      if (busCust?.local_display_name) {
        const customerRecord = Array.isArray(busCust.customers)
          ? busCust.customers[0]
          : busCust.customers;
        customer = {
          name: busCust.local_display_name,
          note: busCust.local_note,
          globalCode: customerRecord?.global_code,
        };
      }
    } else {
      const { data: custProfile } = await admin
        .from("profiles")
        .select("display_name")
        .eq("id", user.id)
        .maybeSingle();
      if (custProfile?.display_name) customer = { name: custProfile.display_name };
    }

    // The store owner's plan decides the watermark. A failed lookup keeps the
    // usual mark rather than failing the statement.
    let watermark: StatementWatermark = "brand";
    if (header.business_id) {
      const { data: plan } = await admin.rpc("service_business_plan", {
        p_business_id: header.business_id,
      });
      const info = plan as { enforced?: boolean; features?: { statement_watermark?: boolean } } | null;
      if (info?.enforced) {
        watermark = info.features?.statement_watermark ? "free" : "none";
      }
    }

    // Step 5: Render PDF Document
    const pdfBytes = await buildStatementPdf(
      header as StatementHeader,
      items,
      business,
      customer,
      businessLogo,
      platformLogoBytes,
      watermark,
    );

    const hash = await sha256Hex(pdfBytes.buffer as ArrayBuffer);
    // The verification code stays in the database only; a signed-URL holder
    // must not implicitly learn the public verification code from the path.
    const objectPath = `statements/${header.id}/${crypto.randomUUID()}.pdf`;

    // Step 6: Upload PDF to Supabase Storage bucket 'statements'
    const { error: uploadError } = await admin.storage
      .from("statements")
      .upload(objectPath, pdfBytes, {
        contentType: "application/pdf",
        upsert: true,
      });

    if (uploadError) throw uploadError;

    // Step 7: Lock PDF metadata and hash in database
    const { error: attachError } = await admin.rpc("service_attach_statement_document", {
      p_statement_id: header.id,
      p_object_path: objectPath,
      p_sha256_hex: hash,
    });

    if (attachError) throw attachError;

    // Step 8: Create Signed Download URL
    const { data: signedData, error: signError } = await admin.storage
      .from("statements")
      .createSignedUrl(objectPath, 3600);

    if (signError || !signedData) throw signError ?? new Error("signed_url_failed");
    const forwardedHost = request.headers.get("x-forwarded-host")
      ?? request.headers.get("host");
    const forwardedProto = request.headers.get("x-forwarded-proto") ?? "http";
    const forwardedPort = request.headers.get("x-forwarded-port");
    const publicHost = forwardedHost && forwardedPort && !forwardedHost.includes(":")
      ? `${forwardedHost}:${forwardedPort}`
      : forwardedHost;
    const requestOrigin = Deno.env.get("PUBLIC_API_URL") ?? (publicHost
      ? `${forwardedProto}://${publicHost}`
      : new URL(request.url).origin);
    const publicSignedUrl = signedData.signedUrl.replace(
      /^http:\/\/kong:8000/,
      requestOrigin,
    );

    return json(
      request,
      {
        statementId: header.id,
        // verificationCode intentionally omitted — it stays in the database
        // only and is validated via the public verify-statement endpoint.
        // Exposing it here would let a PDF holder bypass the verification chain.
        scope: header.scope,
        periodFrom: header.period_from,
        periodTo: header.period_to,
        currencyCode: header.currency_code,
        openingBalance: header.opening_balance,
        totalDebits: header.total_debits,
        totalCredits: header.total_credits,
        closingBalance: header.closing_balance,
        pdfObjectPath: objectPath,
        signedUrl: publicSignedUrl,
        sha256Hex: hash,
      },
      201,
    );
  } catch (error) {
    const message = error instanceof Error ? error.message : "unknown_error";
    if (message === "unauthorized") {
      return errorResponse(request, 401, "unauthorized", "Authentication is required.");
    }
    // Whitelist of intentional error codes. Raw database/storage/RPC error
    // messages must never leak to the caller; they are logged server-side
    // and surfaced as a generic internal_error instead.
    const safeCodes: Record<string, number> = {
      invalid_json: 400,
      statement_creation_failed: 400,
      signed_url_failed: 502,
      statement_font_unavailable: 503,
    };
    const status = safeCodes[message];
    if (status) {
      return errorResponse(request, status, message, "Unable to generate the statement document.");
    }
    console.error("generate-statement failed:", error);
    return errorResponse(request, 500, "internal_error", "Unable to generate the statement document.");
  }
});
