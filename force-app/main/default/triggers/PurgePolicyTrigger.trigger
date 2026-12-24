// A exclusão manual é permitida: as execuções guardam a própria consulta e não dependem da política.
trigger PurgePolicyTrigger on PurgePolicy__c(before insert, before update) {
    PurgeStore.rejectManualChanges(Trigger.new);
}
