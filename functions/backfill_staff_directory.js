const { initializeApp } = require('firebase-admin/app');
const { FieldPath, getFirestore } = require('firebase-admin/firestore');
const { syncStaffDirectory } = require('./staff_directory');

async function main() {
  const projectId = process.argv[2];
  if (!projectId) throw new Error('Provide an explicit Firebase project ID');
  initializeApp({ projectId });
  const db = getFirestore();
  const query = db.collection('roles').orderBy(FieldPath.documentId()).limit(100);
  let count = 0;
  for (let page = await query.get(); !page.empty;
    page = await query.startAfter(page.docs.at(-1)).get()) {
    for (const doc of page.docs) {
      await syncStaffDirectory(db, doc.id);
      count++;
    }
  }
  console.log(`Processed ${count} staff records`);
}

main().catch((error) => {
  console.error(error);
  process.exitCode = 1;
});
