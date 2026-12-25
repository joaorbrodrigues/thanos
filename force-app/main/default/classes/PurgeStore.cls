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
        } catch (DmlException e) {
            // RunningKey__c é o único campo exclusivo: outra execução do objeto começou ao mesmo tempo.
            if (e.getDmlType(0) == StatusCode.DUPLICATE_VALUE) {
                throw new PurgeException(PurgeService.ALREADY_RUNNING);
            }
            throw e;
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
     * @description Chamado pelo gatilho, onde o status e o objeto estão sempre disponíveis. O campo único
     *              garante uma execução por objeto mesmo com pedidos simultâneos, que a contagem não detecta.
     **/
    public static void setRunningKeys(List<PurgeRun__c> runs) {
        for (PurgeRun__c run : runs) {
            run.RunningKey__c = PurgeService.RUNNING.contains(run.Status__c) ? run.ObjectApiName__c : null;
        }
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
