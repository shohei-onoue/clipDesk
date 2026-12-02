const { initializeApp } = require('firebase-admin/app');
const { FieldPath, getFirestore } = require('firebase-admin/firestore');
const { syncRequestSummary } = require('./request_summary');

async function main() {
  const projectId = process.argv[2];
  if (!projectId) throw new Error('Provide an explicit Firebase project ID');
  initializeApp({ projectId });
  const db = getFirestore();
  const query = db.collection('requests').orderBy(FieldPath.documentId()).limit(100);
  let page = await query.get();
  let count = 0;
  while (!page.empty) {
    for (const doc of page.docs) {
      await syncRequestSummary(db, doc.id);
      count++;
    }
    page = await query.startAfter(page.docs.at(-1)).get();
  }
  console.log(`Processed ${count} requests`);
}
main().catch((error) => {
  console.error(error);
  process.exitCode = 1;
});
