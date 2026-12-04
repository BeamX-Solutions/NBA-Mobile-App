"use client";

import { useCallback, useState } from "react";

import { ConfirmButton } from "@/components/confirm";
import { Avatar } from "@/components/ui";
import { formatDateTime } from "@/lib/format";
import { supabase } from "@/lib/supabase";
import { useAsyncData } from "@/lib/use-async-data";

/**
 * SCN change requests: approved members of this branch asking to change their
 * Supreme Court Number.
 *
 * Branch decision, 3 December 2026, after the NBA Anaocha portal: a member
 * may edit their SCN once approved, subject to the branch's approval. Nothing
 * changes on their profile until an administrator here approves it, and the
 * database refuses an approval for an SCN another account already holds.
 *
 * Decisions go through review_scn_change, never a direct update. An approval
 * does not reach certificates already issued: each keeps the SCN it was
 * issued with (branch ruling, 4 December 2026). One issued with a wrong SCN
 * is revoked, on the lawyer's application.
 */

interface ScnRequest {
  id: string;
  current_scn: string | null;
  requested_scn: string;
  reason: string;
  created_at: string;
  // Named foreign key: the table references profiles through user_id and
  // reviewed_by, so a bare embed is ambiguous (PGRST201).
  member: { full_name: string; email: string; phone: string | null } | null;
}

export function ScnChangeRequests() {
  const fetchRequests = useCallback(async () => {
    // RLS limits this to the administrator's own branch.
    const { data, error } = await supabase
      .from("scn_change_requests")
      .select(
        "id, current_scn, requested_scn, reason, created_at, member:profiles!scn_change_requests_user_id_fkey(full_name, email, phone)",
      )
      .eq("status", "pending")
      .order("created_at", { ascending: true });

    if (error) throw new Error(`The SCN change requests could not be loaded. ${error.message}`);
    return data as unknown as ScnRequest[];
  }, []);

  const { data, error, reload } = useAsyncData(fetchRequests);

  return (
    <>
      <h2 className="mt-10 text-sm font-semibold uppercase tracking-wide text-ink-muted">
        SCN change requests ({data?.length ?? 0})
      </h2>
      <p className="mt-1 max-w-2xl text-sm text-ink-muted">
        Approved members asking to change their Supreme Court Number. Check the new number against
        your roll: their SCN changes only when you approve.
      </p>

      {error !== null ? (
        <div className="mt-3 rounded-[var(--radius-card)] border border-red-200 bg-red-50 p-6 text-center">
          <p className="text-sm text-red-800">{error}</p>
          <button
            onClick={reload}
            className="mt-3 rounded-[var(--radius-input)] border border-red-300 px-3 py-1.5 text-sm font-medium text-red-800"
          >
            Try again
          </button>
        </div>
      ) : data === null ? (
        <p className="mt-3 text-sm text-ink-muted">Loading SCN change requests…</p>
      ) : data.length === 0 ? (
        <p className="mt-3 rounded-[var(--radius-card)] border border-hairline bg-surface p-6 text-center text-sm text-ink-muted">
          No SCN changes are waiting.
        </p>
      ) : (
        <div className="mt-3 space-y-4">
          {data.map((r) => (
            <ScnRequestCard key={r.id} request={r} onDecided={reload} />
          ))}
        </div>
      )}
    </>
  );
}

function ScnRequestCard({ request, onDecided }: { request: ScnRequest; onDecided: () => void }) {
  const [reason, setReason] = useState("");
  const [busy, setBusy] = useState(false);
  const [actionError, setActionError] = useState<string | null>(null);
  const name = request.member?.full_name ?? "This member";

  async function decide(approve: boolean) {
    if (!approve && reason.trim() === "") {
      setActionError("A reason is required, so they know why.");
      return;
    }
    setBusy(true);
    setActionError(null);
    try {
      const { error } = await supabase.rpc("review_scn_change", {
        p_request_id: request.id,
        p_approve: approve,
        p_reason: approve ? null : reason.trim(),
      });
      if (error) {
        setActionError(`The decision could not be saved: ${error.message}`);
        return;
      }
      onDecided();
    } finally {
      setBusy(false);
    }
  }

  return (
    <section className="rounded-[var(--radius-card)] border border-hairline bg-surface p-6">
      <div className="flex flex-wrap items-start gap-4">
        <Avatar name={name} />
        <dl className="grid flex-1 gap-x-8 gap-y-2 text-sm sm:grid-cols-2">
          <Detail label="Name" value={name} />
          <Detail label="Email" value={request.member?.email ?? "—"} />
          <Detail label="Current SCN" value={request.current_scn ?? "Not recorded"} tabular />
          <Detail label="Requested SCN" value={request.requested_scn} tabular emphasis />
          <Detail label="Their reason" value={request.reason} />
          <Detail label="Requested" value={formatDateTime(request.created_at)} />
        </dl>
      </div>

      {actionError !== null ? (
        <p
          role="alert"
          className="mt-4 rounded-[var(--radius-input)] bg-red-50 px-3 py-2 text-sm text-red-800 ring-1 ring-red-200"
        >
          {actionError}
        </p>
      ) : null}

      <div className="mt-4 grid gap-6 md:grid-cols-2">
        <div>
          <ConfirmButton
            label="Approve change"
            busy={busy}
            disabled={busy}
            title={`Change ${name}'s SCN?`}
            body={`Their SCN changes from ${request.current_scn ?? "not recorded"} to ${request.requested_scn} straight away, for every certificate issued from now on, including those for transactions already in progress. Certificates already issued keep the old SCN; if one must be corrected, revoke it on their application. Check the new number against your roll first.`}
            confirmLabel="Approve"
            onConfirm={() => decide(true)}
            className="rounded-[var(--radius-input)] bg-brand-600 px-4 py-2 font-semibold text-white transition hover:bg-brand-700 disabled:opacity-50"
          />
        </div>

        <div>
          <label htmlFor={`scn-reason-${request.id}`} className="text-sm font-medium text-ink">
            Reject
          </label>
          <p className="mt-1 text-sm text-ink-muted">
            They keep their current SCN and are shown your reason.
          </p>
          <textarea
            id={`scn-reason-${request.id}`}
            rows={2}
            value={reason}
            onChange={(e) => setReason(e.target.value)}
            placeholder="e.g. our roll shows a different number"
            className="mt-2 w-full rounded-[var(--radius-input)] border border-hairline px-3 py-2 text-sm outline-none focus:border-brand-500 focus:ring-2 focus:ring-brand-100"
          />
          <ConfirmButton
            label="Reject change"
            busy={busy}
            disabled={busy}
            tone="danger"
            title={`Reject ${name}'s SCN change?`}
            body="Their SCN stays as it is. They will see the reason you have given and can send a new request."
            confirmLabel="Reject"
            onConfirm={() => decide(false)}
            className="mt-2 rounded-[var(--radius-input)] border border-red-300 px-4 py-2 font-semibold text-red-700 transition hover:bg-red-50 disabled:opacity-50"
          />
        </div>
      </div>
    </section>
  );
}

function Detail({
  label,
  value,
  tabular = false,
  emphasis = false,
}: {
  label: string;
  value: string;
  tabular?: boolean;
  emphasis?: boolean;
}) {
  return (
    <div>
      <dt className="text-xs uppercase tracking-wide text-ink-muted">{label}</dt>
      <dd className={`mt-0.5 text-ink ${tabular ? "tabular" : ""} ${emphasis ? "font-semibold" : ""}`}>
        {value}
      </dd>
    </div>
  );
}
