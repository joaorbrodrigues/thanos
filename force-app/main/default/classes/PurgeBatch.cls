/**
 * @description Motor único do expurgo: conta os registros (simulação) ou os exclui (após aprovação).
 *              Roda em modo de sistema; o acesso é controlado por PurgeService.
 **/
public without sharing class PurgeBatch implements Database.Batchable<SObject>, Database.Stateful {
    public static final Integer COUNT_SCOPE = 2000;
    private static final Integer MAX_ERRORS = 20;

    private final Id runId;
    private final String query;
    private final Boolean isDelete;
    private final List<Id> nextPolicyIds;
    private Integer matched = 0;
    private Integer deleted = 0;
    private Integer failed = 0;
    private List<String> errors = new List<String>();

    public PurgeBatch(Id runId, String query, Boolean isDelete) {
        this(runId, query, isDelete, new List<Id>());
    }

    public PurgeBatch(Id runId, String query, Boolean isDelete, List<Id> nextPolicyIds) {
        this.runId = runId;
        this.query = query;
        this.isDelete = isDelete;
        this.nextPolicyIds = nextPolicyIds;
    }

    public Database.QueryLocator start(Database.BatchableContext bc) {
        return Database.getQueryLocator(query, AccessLevel.SYSTEM_MODE);
    }

    public void execute(Database.BatchableContext bc, List<SObject> scope) {
        if (!isDelete) {
            matched += scope.size();
            return;
        }

        // Sucesso parcial: um registro bloqueado não impede a exclusão dos demais.
        for (Database.DeleteResult result : Database.delete(scope, false, AccessLevel.SYSTEM_MODE)) {
            if (result.isSuccess()) {
                deleted++;
                continue;
            }
            failed++;
            if (errors.size() < MAX_ERRORS) {
                errors.add(result.getId() + ': ' + result.getErrors()[0].getMessage());
            }
        }
        PurgeStore.saveRun(new PurgeRun__c(Id = runId, DeletedCount__c = deleted, FailedCount__c = failed));
    }

    public void finish(Database.BatchableContext bc) {
        saveResult(bc);
        PurgeService.startNextScheduled(nextPolicyIds);
    }

    private void saveResult(Database.BatchableContext bc) {
        PurgeRun__c run = [SELECT Id, Status__c, IsScheduled__c FROM PurgeRun__c WHERE Id = :runId WITH SYSTEM_MODE];
        if (run.Status__c == PurgeService.STATUS_CANCELLED) {
            return;
        }

        AsyncApexJob job = [
            SELECT NumberOfErrors, ExtendedStatus
            FROM AsyncApexJob
            WHERE Id = :bc.getJobId()
            WITH SYSTEM_MODE
        ];
        Boolean hasBatchErrors = job.NumberOfErrors > 0;
        if (hasBatchErrors) {
            errors.add(job.NumberOfErrors + ' lote(s) interrompido(s): ' + job.ExtendedStatus);
        }
        run.ErrorSummary__c = String.join(errors, '\n').left(32000);

        if (isDelete) {
            run.DeletedCount__c = deleted;
            run.FailedCount__c = failed;
            if (run.IsScheduled__c) {
                // A execução automática não tem simulação prévia.
                run.MatchedCount__c = deleted + failed;
            }
            run.FinishedAt__c = Datetime.now();
            run.Status__c = failed > 0 || hasBatchErrors
                ? PurgeService.STATUS_COMPLETED_WITH_ERRORS
                : PurgeService.STATUS_COMPLETED;
        } else {
            run.MatchedCount__c = matched;
            run.CountedAt__c = Datetime.now();
            if (hasBatchErrors) {
                run.Status__c = PurgeService.STATUS_FAILED;
            } else {
                run.Status__c = matched == 0 ? PurgeService.STATUS_COMPLETED : PurgeService.STATUS_AWAITING_APPROVAL;
            }
        }
        PurgeStore.saveRun(run);
    }
}
