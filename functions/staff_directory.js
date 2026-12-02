const approvedRoles = ['staff', 'editor', 'requester'];

async function syncStaffDirectory(db, uid) {
  const roleRef = db.collection('roles').doc(uid);
  const profileRef = db.collection('users').doc(uid);
  const directoryRef = db.collection('staffDirectory').doc(uid);
  await db.runTransaction(async (tx) => {
    const [role, profile] = await tx.getAll(roleRef, profileRef);
    if (!approvedRoles.includes(role.data()?.role) || !profile.exists) {
      tx.delete(directoryRef);
      return;
    }
    const name = profile.data().name;
    tx.set(directoryRef, { name: typeof name === 'string' ? name : '' });
  });
}

module.exports = { syncStaffDirectory };
