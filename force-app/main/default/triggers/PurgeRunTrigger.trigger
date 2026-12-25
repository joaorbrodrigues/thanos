trigger PurgeRunTrigger on PurgeRun__c(before insert, before update, before delete) {
    PurgeStore.rejectManualChanges(Trigger.isDelete ? Trigger.old : Trigger.new);
    if (!Trigger.isDelete) {
        PurgeStore.setRunningKeys(Trigger.new);
    }
}
