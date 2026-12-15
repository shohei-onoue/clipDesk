// The dashboard and notification filtering use only these selected fields.
function requestSummary(data) {
  return {
    status: data.status,
    source: data.source ?? null,
    title: data.title ?? '',
    requesterId: data.requesterId,
    editorId: data.editorId ?? null,
    requesterName: data.requesterName ?? null,
    editorName: data.editorName ?? null,
    dueDate: data.dueDate ?? null,
    createdAt: data.createdAt ?? null,
    approvedVersion: data.approvedVersion ?? null,
    submissionCount: data.submissionCount ?? 0,
    inquirerIds: data.inquirerIds ?? [],
    brief: {
      videoType: data.brief?.videoType ?? '',
      platform: data.brief?.platform ?? '',
    },
  };
}

async function syncRequestSummary(db, id) {
  const source = db.collection('requests').doc(id);
  const target = db.collection('requestSummaries').doc(id);
  // Read the current record so delayed events cannot restore stale summaries.
  await db.runTransaction(async (tx) => {
    const snapshot = await tx.get(source);
    if (!snapshot.exists || snapshot.data().status === 'posted') {
      tx.delete(target);
    } else {
      tx.set(target, requestSummary(snapshot.data()));
    }
  });
}

module.exports = { requestSummary, syncRequestSummary };
