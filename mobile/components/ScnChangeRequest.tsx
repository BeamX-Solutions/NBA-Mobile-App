import { useCallback, useEffect, useState } from 'react';
import { StyleSheet, Text, View } from 'react-native';

import { Button } from '@/components/ui/Button';
import { TextField } from '@/components/ui/Field';
import { ConfirmDialog } from '@/components/ui/States';
import type { ScnChangeRequest as Request } from '@/lib/database.types';
import { supabase } from '@/lib/supabase';
import { fontSize, palette, radius, spacing } from '@/theme/tokens';

/**
 * An approved member asks their branch to change their SCN.
 *
 * Branch decision, 3 December 2026, after the NBA Anaocha portal: the member
 * edits it, subject to the branch's approval. The SCN itself stays locked on
 * this screen; this is the request, and nothing changes until the branch
 * approves it in the console. The database enforces that too
 * (20261203100000_scn_change_requests).
 *
 * A member not yet approved never sees this: they correct their SCN on the
 * membership screen and resubmit.
 */
export function ScnChangeRequest({
  userId,
  currentScn,
  onApproved,
}: {
  userId: string;
  currentScn: string | null;
  /** Called when the latest request has been approved, so the profile can be refreshed. */
  onApproved: () => void;
}) {
  const [latest, setLatest] = useState<Request | null | undefined>(undefined);
  const [loadError, setLoadError] = useState<string | null>(null);
  const [open, setOpen] = useState(false);
  const [scn, setScn] = useState('');
  const [reason, setReason] = useState('');
  const [error, setError] = useState<string | null>(null);
  const [busy, setBusy] = useState(false);
  const [confirmingWithdraw, setConfirmingWithdraw] = useState(false);

  const load = useCallback(async () => {
    setLoadError(null);
    // Scoped to this user: a branch administrator's RLS ceiling is the whole
    // branch's requests.
    const { data, error: queryError } = await supabase
      .from('scn_change_requests')
      .select('*')
      .eq('user_id', userId)
      .order('created_at', { ascending: false })
      .limit(1)
      .maybeSingle();
    if (queryError) {
      setLoadError('Your SCN change requests could not be loaded.');
      return;
    }
    setLatest((data as Request | null) ?? null);
  }, [userId]);

  useEffect(() => {
    load();
  }, [load]);

  // The profile on this screen may predate an approval made since it loaded.
  useEffect(() => {
    if (latest?.status === 'approved' && latest.requested_scn !== currentScn) onApproved();
  }, [latest, currentScn, onApproved]);

  async function submit() {
    setError(null);
    if (scn.trim() === '') {
      setError('Enter the new SCN.');
      return;
    }
    if (reason.trim() === '') {
      setError('Say why it should change, so your branch can check it.');
      return;
    }
    setBusy(true);
    try {
      const { error: rpcError } = await supabase.rpc('request_scn_change', {
        p_scn: scn.trim(),
        p_reason: reason.trim(),
      });
      if (rpcError) {
        // The function's messages are written for the member.
        setError(rpcError.message || 'The request could not be sent. Please try again.');
        return;
      }
      setOpen(false);
      setScn('');
      setReason('');
      await load();
    } finally {
      setBusy(false);
    }
  }

  async function withdraw() {
    setConfirmingWithdraw(false);
    setBusy(true);
    setError(null);
    try {
      const { error: rpcError } = await supabase.rpc('withdraw_scn_change');
      if (rpcError) {
        setError('The request could not be withdrawn. Please try again.');
        return;
      }
      await load();
    } finally {
      setBusy(false);
    }
  }

  if (latest === undefined && loadError === null) return null;

  if (loadError !== null) {
    return (
      <View style={styles.block}>
        <Text style={styles.error}>{loadError}</Text>
        <Button label="Try again" variant="outline" onPress={load} />
      </View>
    );
  }

  if (latest?.status === 'pending') {
    return (
      <View style={styles.block}>
        <Text style={styles.title}>SCN change awaiting your branch</Text>
        <Text style={styles.body}>
          You asked to change it to <Text style={styles.strong}>{latest.requested_scn}</Text>. Your
          SCN stays as it is until your branch approves.
        </Text>
        {error !== null ? <Text style={styles.error}>{error}</Text> : null}
        <Button
          label="Withdraw request"
          variant="danger"
          loading={busy}
          onPress={() => setConfirmingWithdraw(true)}
        />
        <ConfirmDialog
          visible={confirmingWithdraw}
          title="Withdraw your SCN change?"
          body="Your branch will no longer see it. You can make a new request at any time."
          confirmLabel="Withdraw"
          destructive
          busy={busy}
          onConfirm={withdraw}
          onCancel={() => setConfirmingWithdraw(false)}
        />
      </View>
    );
  }

  return (
    <View style={styles.block}>
      {latest?.status === 'rejected' ? (
        <View style={styles.notice}>
          <Text style={styles.title}>Your last SCN change was not approved</Text>
          <Text style={styles.body}>
            {latest.requested_scn}: {latest.rejection_reason ?? 'Your branch did not approve it.'}
          </Text>
        </View>
      ) : null}

      {open ? (
        <>
          <TextField
            label="New SCN"
            value={scn}
            onChangeText={setScn}
            autoCapitalize="characters"
            autoCorrect={false}
            placeholder="As it appears on the Supreme Court roll"
          />
          <TextField
            label="Reason"
            value={reason}
            onChangeText={setReason}
            placeholder="e.g. I mistyped it when I registered"
            hint="Your branch checks the new SCN against its roll before approving."
          />
          <Text style={styles.caution}>
            Certificates already issued keep the SCN they were issued with. The new SCN applies only
            to certificates issued after your branch approves it.
          </Text>
          {error !== null ? <Text style={styles.error}>{error}</Text> : null}
          <Button label="Send to my branch" onPress={submit} loading={busy} />
          <Button
            label="Cancel"
            variant="outline"
            onPress={() => {
              setOpen(false);
              setError(null);
            }}
            style={styles.secondary}
          />
        </>
      ) : (
        <Button label="Request SCN change" variant="outline" onPress={() => setOpen(true)} />
      )}
    </View>
  );
}

const styles = StyleSheet.create({
  block: {
    backgroundColor: palette.surfaceMuted,
    borderRadius: radius.input,
    padding: spacing.md,
    marginBottom: spacing.lg,
  },
  notice: {
    marginBottom: spacing.md,
  },
  title: {
    fontSize: fontSize.label,
    color: palette.text,
    fontWeight: '600',
    marginBottom: spacing.xs,
  },
  body: {
    fontSize: fontSize.caption,
    color: palette.textMuted,
    lineHeight: 17,
    marginBottom: spacing.md,
  },
  strong: {
    color: palette.text,
    fontWeight: '600',
  },
  error: {
    fontSize: fontSize.caption,
    color: palette.danger,
    marginBottom: spacing.md,
  },
  caution: {
    fontSize: fontSize.caption,
    color: palette.danger,
    lineHeight: 17,
    marginBottom: spacing.md,
  },
  secondary: {
    marginTop: spacing.sm,
  },
});
