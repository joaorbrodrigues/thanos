import { api } from 'lwc';
import LightningModal from 'lightning/modal';

export default class PurgeApproversModal extends LightningModal {
    @api approvers = [];

    get title() {
        return `Aprovadores (${this.approvers.length})`;
    }

    get hasApprovers() {
        return this.approvers.length > 0;
    }

    handleClose() {
        this.close();
    }
}
