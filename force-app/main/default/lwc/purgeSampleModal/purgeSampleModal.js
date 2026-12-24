import { api } from 'lwc';
import LightningModal from 'lightning/modal';

export default class PurgeSampleModal extends LightningModal {
    @api title;
    @api records = [];

    get hasRecords() {
        return this.records.length > 0;
    }

    handleOpenRecord(event) {
        // Ctrl/Cmd/Shift + clique abre no navegador e mantém a amostra aberta.
        if (event.ctrlKey || event.metaKey || event.shiftKey) {
            return;
        }
        event.preventDefault();
        // A navegação é feita por quem abriu o modal: aqui dentro ela não tem acesso às abas do app.
        this.close(event.currentTarget.dataset.id);
    }

    handleClose() {
        this.close();
    }
}
