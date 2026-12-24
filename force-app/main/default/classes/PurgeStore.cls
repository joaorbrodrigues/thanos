/**
 * @description Único caminho de gravação de políticas e execuções de expurgo.
 *              Os gatilhos dos dois objetos rejeitam qualquer alteração feita fora desta classe,
 *              inclusive por administradores, para que a consulta aprovada seja a que foi simulada.
 **/
public without sharing class PurgeStore {
    private static Boolean isSaving = false;

    public static void savePolicies(List<PurgePolicy__c> policies) {
        isSaving = true;
        try {
            upsert as system policies;
        } finally {
            isSaving = false;
        }
    }

    public static void saveRuns(List<PurgeRun__c> runs) {
        isSaving = true;
        try {
            upsert as system runs;
        } finally {
            isSaving = false;
        }
    }

    public static void savePolicy(PurgePolicy__c policy) {
        savePolicies(new List<PurgePolicy__c>{ policy });
    }

    public static void saveRun(PurgeRun__c run) {
        saveRuns(new List<PurgeRun__c>{ run });
    }

    /**
     * @description Chamado pelos gatilhos.
     **/
    public static void rejectManualChanges(List<SObject> records) {
        if (isSaving) {
            return;
        }
        for (SObject record : records) {
            record.addError('Este registro só pode ser alterado pelo app Thanos.');
        }
    }
}
